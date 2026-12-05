#!/bin/sh
# Container entrypoint (feature 031). Sequence: specs/031-containerized-runtime/
# contracts/compose-services.md. Identity is derived only in Elixir
# (`mix autonomous.instance`); this script never recomputes it.
#
#   dev image:     entrypoint <shell|console|test [mix test args]|segment|identity|init-session>
#   release image: entrypoint <release|segment|identity|init-session>
#
# The image decides the shape: the release image carries /app/bin/autonomous and
# no mise; the dev image is the opposite.
#
# `init-session` (feature 061) is the one-off container of `scripts/autonomous init`: the same
# pre-VM steps a session needs, then `Autonomous.Init.Cli.main/0`; no instance lock, no
# instance.json, no cookie, no display. Inputs: AUTONOMOUS_INIT_STATE, AUTONOMOUS_INIT_ATTEMPT (1, 2, or publish: feature 062, the container that
# pushes and opens the pull request, no session).
#
# Exit codes: 75 = target already served by another instance (lock held); 2 = init-session
# inputs missing or invalid.
set -eu

cmd="${1:-shell}"
[ "$#" -gt 0 ] && shift

# erlexec aborts at app start when SHELL is unset (e.g. under `docker run`).
export SHELL="${SHELL:-/bin/sh}"

say() { printf 'autonomous: %s\n' "$*" >&2; }
warn() { printf 'autonomous: warning: %s\n' "$*" >&2; }
die() { say "$*"; exit 1; }

# ---- Target image PATH (feature 053) -------------------------------------------------
# The target image puts its managers' `path` directories first in the image PATH and lists
# them in AUTONOMOUS_TARGET_PATH. This step takes them out again (first match each, order of
# the rest kept), so every helper below (python3, node, git, gh, mise) and the VM run on the
# base toolchain: a manager that ships its own python3 or erl must not decide what boots the
# orchestrator. Sessions get the directories back, first, from their launch env
# (Autonomous.SessionPath). `docker exec` shells do not pass through here and keep the image
# PATH. AUTONOMOUS_TARGET_PATH empty or unset: nothing changes.
target_path_strip() {
  [ -n "${AUTONOMOUS_TARGET_PATH:-}" ] || return 0
  # Lists are split with parameter expansion, not IFS, so word splitting stays untouched.
  tps_path="$PATH"
  tps_dirs="$AUTONOMOUS_TARGET_PATH:"
  while [ -n "$tps_dirs" ]; do
    tps_dir="${tps_dirs%%:*}"
    tps_dirs="${tps_dirs#*:}"
    [ -n "$tps_dir" ] || continue
    tps_new=""
    tps_done=0
    tps_rest="$tps_path:"
    while [ -n "$tps_rest" ]; do
      tps_entry="${tps_rest%%:*}"
      tps_rest="${tps_rest#*:}"
      if [ "$tps_done" = 0 ] && [ "$tps_entry" = "$tps_dir" ]; then
        tps_done=1
        continue
      fi
      tps_new="${tps_new:+$tps_new:}$tps_entry"
    done
    tps_path="$tps_new"
  done
  PATH="$tps_path"
  export PATH
}

# Runs before every other step, the account step included.
target_path_strip

# ---- Account entry for an arbitrary uid (feature 050) -------------------------------
# Docker adds no passwd entry for `--user <uid>:<gid>`. Without one OpenSSH exits, git
# has no default identity, Node's os.userInfo() throws and HOME is `/`. When the uid has
# no entry, answer those lookups from a per-container passwd/group pair with nss_wrapper
# (LD_PRELOAD is ignored by setuid binaries, so `su` still reads the real /etc/passwd:
# no privilege path). No system file is made writable. A uid that already has an entry
# (every local build, 1000 on a published image) makes this a no-op.
account_identity() {
  ai_uid="$(id -u)"
  ai_gid="$(id -g)"
  # Without getent (a minimal PATH, as in the step tests) the lookup cannot be made: no-op.
  command -v getent >/dev/null 2>&1 || return 0
  if getent passwd "$ai_uid" >/dev/null 2>&1; then
    return 0
  fi
  ai_lib=""
  for ai_f in /usr/lib/*/libnss_wrapper.so /usr/lib/libnss_wrapper.so; do
    [ -e "$ai_f" ] && { ai_lib="$ai_f"; break; }
  done
  [ -n "$ai_lib" ] \
    || die "no account entry for uid $ai_uid:$ai_gid and libnss_wrapper.so is missing from this image"
  ai_dir="${AUTONOMOUS_NSS_DIR:-/tmp/autonomous-nss}"
  if ! { mkdir -p "$ai_dir" \
    && { grep -v '^autonomous:' /etc/passwd || true; } > "$ai_dir/passwd.$$" \
    && printf 'autonomous:x:%s:%s:autonomous:/home/autonomous:/bin/bash\n' "$ai_uid" "$ai_gid" >> "$ai_dir/passwd.$$" \
    && cat /etc/group > "$ai_dir/group.$$" \
    && { awk -F: -v g="$ai_gid" '$3 == g { found = 1 } END { exit !found }' "$ai_dir/group.$$" \
         || printf 'autonomous-%s:x:%s:\n' "$ai_gid" "$ai_gid" >> "$ai_dir/group.$$"; } \
    && mv -f "$ai_dir/passwd.$$" "$ai_dir/passwd" \
    && mv -f "$ai_dir/group.$$" "$ai_dir/group"; } 2>/dev/null; then
    rm -f "$ai_dir/passwd.$$" "$ai_dir/group.$$" 2>/dev/null || true
    die "cannot write the account files for uid $ai_uid:$ai_gid under $ai_dir"
  fi
  NSS_WRAPPER_PASSWD="$ai_dir/passwd"
  NSS_WRAPPER_GROUP="$ai_dir/group"
  LD_PRELOAD="libnss_wrapper.so${LD_PRELOAD:+:$LD_PRELOAD}"
  export NSS_WRAPPER_PASSWD NSS_WRAPPER_GROUP LD_PRELOAD
  if [ -z "${HOME:-}" ] || [ "$HOME" = / ]; then
    HOME=/home/autonomous
    USER=autonomous
    export HOME USER
  fi
}

# Runs before every other step (including the smoke hooks below, which read $HOME).
account_identity

# ---- ACP adapter (feature 065) ---------------------------------------------------
# jido_harness v3 spawns `claude-agent-acp` for every session. An image built before 065
# lacks it: refuse here, naming the package, rather than fail at the first phase.
acp_adapter() {
  command -v claude-agent-acp >/dev/null 2>&1 \
    || die "claude-agent-acp is not installed in this image (npm @agentclientprotocol/claude-agent-acp); rebuild the image"
  acp_version="$(claude-agent-acp --version 2>/dev/null | tr -d '[:space:]')"
  [ -n "$acp_version" ] \
    || die "claude-agent-acp is installed but reports no version; rebuild the image"
  # The image sets CLAUDE_CODE_EXECUTABLE (acp_adapter_pin_test guards the ENV line); when
  # set it must name a runnable CLI, when unset the adapter falls back to its bundled one.
  if [ -n "${CLAUDE_CODE_EXECUTABLE:-}" ]; then
    [ -x "$CLAUDE_CODE_EXECUTABLE" ] \
      || die "CLAUDE_CODE_EXECUTABLE ($CLAUDE_CODE_EXECUTABLE) is not an executable CLI; rebuild the image"
    cli_version="$("$CLAUDE_CODE_EXECUTABLE" --version 2>/dev/null | awk '{print $1}')"
    printf 'autonomous: claude-agent-acp %s (cli %s)\n' "$acp_version" "${cli_version:-unknown}" >&2
  else
    printf 'autonomous: claude-agent-acp %s (cli bundled)\n' "$acp_version" >&2
  fi
}

# Smoke hook: run only the ACP adapter check (feature 065).
if [ "$cmd" = "acp-adapter" ]; then
  acp_adapter
  exit 0
fi

# ---- Host CLI config seeding (feature 034, --with-login) -----------------------
# The host's ~/.claude.json is mounted read-only at a seed path, never at
# ~/.claude.json: a host CLI writing that file mid-read tore it for every
# session. Each container gets a private, atomically written copy instead.
CLI_CONFIG_SEED="${AUTONOMOUS_CLI_CONFIG_SEED:-/home/autonomous/.claude.host.json}"

seed_cli_config() {
  [ -e "$CLI_CONFIG_SEED" ] || return 0
  target="$HOME/.claude.json"
  if [ -f /proc/self/mountinfo ] \
    && awk -v t="$target" '$5 == t { found = 1 } END { exit !found }' /proc/self/mountinfo; then
    die "$target is a mount point (stale compose override); remove the ~/.claude.json mount and use scripts/autonomous --with-login"
  fi
  attempt=1
  while :; do
    if err="$(python3 - "$CLI_CONFIG_SEED" <<'PY' 2>&1
import json, sys
try:
    with open(sys.argv[1]) as f:
        ok = isinstance(json.load(f), dict)
except Exception as e:
    print(e)
    sys.exit(1)
if not ok:
    print("top-level value is not a JSON object")
    sys.exit(1)
PY
)"; then
      break
    fi
    [ "$attempt" -lt 5 ] || die "host CLI config $CLI_CONFIG_SEED is not valid JSON: $err"
    attempt=$((attempt + 1))
    sleep 0.2
  done
  tmp="$target.tmp.$$"
  (umask 077; cat "$CLI_CONFIG_SEED" > "$tmp")
  chmod 600 "$tmp"
  mv -f "$tmp" "$target"
}

# Trust the repo and the instance worktree root for orchestrated sessions
# (feature 036). Merges two hasTrustDialogAccepted records into the container-
# private ~/.claude.json: atomic, idempotent (no write when already trusted),
# every other key preserved. Reads/writes nothing else.
trust_workspaces() {
  : "${HOME:?HOME must be set}"
  : "${AUTONOMOUS_REPO:?AUTONOMOUS_REPO must be set}"
  : "${AUTONOMOUS_WORKTREE_ROOT:?AUTONOMOUS_WORKTREE_ROOT must be set}"
  target="$HOME/.claude.json"
  out="$(python3 - "$target" "$AUTONOMOUS_REPO" "$AUTONOMOUS_WORKTREE_ROOT" <<'PY' 2>&1
import json, os, sys
target, repo, root = sys.argv[1], os.path.realpath(sys.argv[2]), os.path.realpath(sys.argv[3])
cfg = {}
if os.path.exists(target):
    try:
        with open(target) as f:
            cfg = json.load(f)
        if not isinstance(cfg, dict):
            raise ValueError("top-level value is not a JSON object")
        if "projects" in cfg and not isinstance(cfg["projects"], dict):
            raise ValueError("projects is not a JSON object")
    except Exception as e:
        print("ERR " + str(e))
        sys.exit(1)
projects = cfg.setdefault("projects", {})
changed = False
for p in (repo, root):
    entry = projects.get(p)
    if not isinstance(entry, dict):
        entry = {}
        projects[p] = entry
        changed = True
    if entry.get("hasTrustDialogAccepted") is not True:
        entry["hasTrustDialogAccepted"] = True
        changed = True
if not changed:
    print("SAME")
    sys.exit(0)
tmp = "%s.tmp.%d" % (target, os.getpid())
fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
with os.fdopen(fd, "w") as f:
    json.dump(cfg, f, indent=2)
    f.flush()
    os.fsync(f.fileno())
os.replace(tmp, target)
print("DONE")
PY
)" || die "container CLI config $target is not a JSON object: ${out#ERR }; not modified"
  if [ "$out" = "SAME" ]; then
    say "$AUTONOMOUS_REPO and $AUTONOMOUS_WORKTREE_ROOT already trusted for agent sessions"
  else
    say "trusted $AUTONOMOUS_REPO and $AUTONOMOUS_WORKTREE_ROOT for agent sessions"
  fi
}

# Publishing credential report (feature 048). Local probes only, no network; exactly one
# `publishing:` line, then one warning per missing piece. Warns only — the orchestrator
# preflight refuses a run that has no usable credential. The one refusal here is a
# forwarded agent socket the container user cannot use (a certain misconfiguration). The
# four variables stay in place: the VM captures and removes them at boot (runtime.exs).
publish_credentials() {
  local sock agent keys token login gh_dir n owner mode
  sock="${SSH_AUTH_SOCK:-}"
  agent=absent
  keys=-
  if [ "${AUTONOMOUS_SSH_AGENT:-}" = 0 ]; then
    agent=disabled
  elif [ -n "$sock" ] && [ -S "$sock" ]; then
    if n="$(ssh-add -l 2>/dev/null)"; then
      agent=forwarded
      keys="$(printf '%s\n' "$n" | grep -c .)"
    else
      case "$?" in
        1) agent=forwarded; keys=0 ;;
        *) agent=unusable ;;
      esac
    fi
  fi

  token=unset
  if [ -n "${GH_TOKEN:-}" ] || [ -n "${GITHUB_TOKEN:-}" ]; then token=set; fi

  # The login is probed without the token, which would otherwise answer for it.
  login=absent
  if env -u GH_TOKEN -u GITHUB_TOKEN gh auth token --hostname github.com >/dev/null 2>&1; then
    login=present
  else
    gh_dir="${GH_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/gh}"
    if [ -f "$gh_dir/hosts.yml" ] && grep -q '^github\.com:' "$gh_dir/hosts.yml" 2>/dev/null; then
      login=keyring-only
    fi
  fi

  say "publishing: ssh-agent=$agent keys=$keys github-host-key=pinned gh-login=$login GH_TOKEN=$token"

  if [ "$agent" = unusable ]; then
    owner="$(stat -c '%u' "$sock" 2>/dev/null || echo '?')"
    mode="$(stat -c '%a' "$sock" 2>/dev/null || echo '?')"
    die "SSH agent socket $sock is not usable by uid $(id -u) (socket owner $owner, mode $mode); fix the host socket permissions or start with --no-ssh-agent"
  fi

  if [ "$token" = unset ]; then
    case "$agent" in
      absent | disabled)
        warn "pushes will fail: no SSH agent forwarded; start one and ssh-add a key, or set GH_TOKEN in .env" ;;
      forwarded)
        if [ "$keys" = 0 ]; then
          warn "SSH agent has no keys; run ssh-add on the host, or set GH_TOKEN in .env"
        fi ;;
    esac
    case "$login" in
      absent)
        warn "PR creation will fail: no gh login; run gh auth login on the host, or set GH_TOKEN in .env" ;;
      keyring-only)
        warn "host gh login is in the OS keyring and not readable here; set GH_TOKEN in .env" ;;
    esac
  elif [ "$agent" = absent ] || [ "$agent" = disabled ]; then
    say "no SSH agent; pushes fall back to HTTPS with GH_TOKEN"
  fi
}

# Advertise the container engine (feature 046) only after a positive probe. The
# overlay sets AUTONOMOUS_CONTAINER_ENGINE_REQUESTED=1; a value for the advertisement
# itself from .env or compose is never honoured (always unset first). Not requested:
# silent, zero docker calls. Requested but unusable: refuse (78) so the wrapper tears
# the sidecar down — never run a session that believes it has an engine and has none.
container_engine() {
  unset AUTONOMOUS_CONTAINER_ENGINE AUTONOMOUS_CONTAINER_ENGINE_VERSION
  [ "${AUTONOMOUS_CONTAINER_ENGINE_REQUESTED:-}" = 1 ] || return 0
  if ! command -v docker >/dev/null 2>&1; then
    say "the container engine was requested but this image has no docker client (declare image.capabilities.docker = true in .autonomous.toml)"
    exit 78
  fi
  ce_bound="${AUTONOMOUS_ENGINE_TIMEOUT:-60}"
  ce_deadline=$(( $(date +%s) + ce_bound ))
  while :; do
    if ce_version="$(docker version --format '{{.Server.Version}}' 2>/dev/null)" && [ -n "$ce_version" ]; then
      break
    fi
    if [ "$(date +%s)" -ge "$ce_deadline" ]; then
      ce_err="$(docker version --format '{{.Server.Version}}' 2>&1 >/dev/null | tail -n1 || true)"
      say "the container engine did not answer within ${ce_bound}s${ce_err:+ (last error: $ce_err)}"
      exit 78
    fi
    sleep 1
  done
  # Instance-start sweep: nothing from a previous instance survives (images and build
  # cache are kept). A failure here only warns — the engine answered.
  ce_ids="$(docker ps -aq 2>/dev/null || true)"
  # shellcheck disable=SC2086
  { [ -z "$ce_ids" ] || docker rm -f -v $ce_ids >/dev/null 2>&1; } \
    && docker network prune -f >/dev/null 2>&1 \
    && docker volume prune -af >/dev/null 2>&1 \
    || warn "could not sweep leftover engine containers, networks or volumes; the next phase boundary retries"
  export AUTONOMOUS_CONTAINER_ENGINE=1 AUTONOMOUS_CONTAINER_ENGINE_VERSION="$ce_version"
  say "container engine: available (engine $ce_version at ${DOCKER_HOST:-the default endpoint})"
}

# VM handover for the dev shape (feature 041). `mise exec` puts the mise tool
# directories ahead of PATH, so declared volume path directories are re-prepended
# inside it (the inner `sh` expands PATH after mise has set it). Unset/empty
# AUTONOMOUS_VOLUME_PATH: today's exact command.
vm_exec() {
  if [ -n "${AUTONOMOUS_VOLUME_PATH:-}" ]; then
    exec mise exec -- sh -c 'PATH="$AUTONOMOUS_VOLUME_PATH:$PATH"; exec "$@"' sh "$@"
  fi
  exec mise exec -- "$@"
}

# Smoke hook: run only the VM handover command line (stubbed `mise` in tests).
if [ "$cmd" = "vm-handover" ]; then
  vm_exec "$@"
fi

# Smoke hook: report the PATH that every later step (and the VM) sees (feature 053).
if [ "$cmd" = "target-path" ]; then
  printf 'PATH=%s\n' "$PATH"
  exit 0
fi

# Smoke hook: run only the account step and report the resolved identity (feature 050).
if [ "$cmd" = "account-identity" ]; then
  printf 'user=%s home=%s\n' "$(id -un)" "${HOME:-}"
  exit 0
fi

# Smoke hook: seed and stop, before any build or identity work.
if [ "$cmd" = "seed-config" ]; then
  seed_cli_config
  exit 0
fi

# Smoke hook: seed, trust, stop — also before any build or identity work.
if [ "$cmd" = "trust-config" ]; then
  seed_cli_config
  trust_workspaces
  exit 0
fi

# Smoke hook: run only the publishing credential report (feature 048).
if [ "$cmd" = "publish-credentials" ]; then
  publish_credentials
  exit 0
fi

# Smoke hook: run only the container-engine step and report what it decided.
if [ "$cmd" = "container-engine" ]; then
  container_engine
  printf 'AUTONOMOUS_CONTAINER_ENGINE=%s VERSION=%s\n' \
    "${AUTONOMOUS_CONTAINER_ENGINE:-0}" "${AUTONOMOUS_CONTAINER_ENGINE_VERSION:-}"
  exit 0
fi

: "${AUTONOMOUS_REPO:?AUTONOMOUS_REPO must be set (start through scripts/autonomous)}"
: "${AUTONOMOUS_ROOT:?AUTONOMOUS_ROOT must be set (start through scripts/autonomous)}"

# ---- 0. Dev shape: prepare the build ---------------------------------------
# Needs network (Hex, GitHub for the pinned jido_* SHAs). Runs before any
# orchestrated session exists.
prepare_build() {
  cd /workspace
  # Hex/rebar live inside the mise elixir install; a declared MISE_DATA_DIR volume
  # (feature 041) starts empty and reinstalls the toolchain without them.
  mise exec -- mix local.hex --force --if-missing || die "mix local.hex failed"
  mise exec -- mix local.rebar --force --if-missing || die "mix local.rebar failed"
  lock_hash="$(sha256sum mix.lock | cut -d' ' -f1)"
  marker="deps/.autonomous_lock_hash"
  if [ ! -f "$marker" ] || [ "$(cat "$marker")" != "$lock_hash" ]; then
    mise exec -- mix deps.get || die "mix deps.get failed"
    printf '%s' "$lock_hash" > "$marker"
  fi
  mise exec -- mix compile || die "mix compile failed"
}

RELEASE_BIN="${AUTONOMOUS_RELEASE_BIN:-/app/bin/autonomous}"
if [ -x "$RELEASE_BIN" ]; then shape=release; else shape=dev; fi

# Feature 061: refuse bad `init-session` inputs (2) before any work.
if [ "$cmd" = "init-session" ]; then
  case "${AUTONOMOUS_INIT_STATE:-}" in
    /?*) ;;
    *) say "AUTONOMOUS_INIT_STATE must be an absolute directory path"; exit 2 ;;
  esac
  [ -d "$AUTONOMOUS_INIT_STATE" ] \
    || { say "AUTONOMOUS_INIT_STATE $AUTONOMOUS_INIT_STATE is not a directory"; exit 2; }
  case "${AUTONOMOUS_INIT_ATTEMPT:-}" in
    1 | 2 | publish) ;;
    *) say "AUTONOMOUS_INIT_ATTEMPT must be 1, 2 or publish"; exit 2 ;;
  esac
fi

case "$shape:$cmd" in
  dev:shell | dev:console | dev:segment | dev:identity | dev:init-session) MIX_ENV=dev ;;
  dev:test) MIX_ENV=test ;;
  release:release | release:segment | release:identity | release:init-session) ;;
  dev:*) die "unknown command '$cmd' for the dev image (shell|console|test|segment|identity|init-session)" ;;
  release:*) die "unknown command '$cmd' for the release image (release|segment|identity|init-session)" ;;
esac

if [ "$shape" = dev ]; then
  export MIX_ENV
  # stdout stays clean: `segment`/`identity` are parsed by the wrapper.
  prepare_build >&2
fi

# `test` needs neither an identity nor the instance lock: it is the host suite
# (require_container is false in the test config) run inside the image.
if [ "$cmd" = "test" ]; then
  exec mise exec -- mix test "$@"
fi

# ---- 1. Derive the identity ---------------------------------------------------
# The derivation lives in Elixir only (Autonomous.Instance); dev asks the Mix
# task, the release evaluates the same function.
derive_identity() {
  if [ "$shape" = dev ]; then
    mise exec -- mix autonomous.instance --repo "$AUTONOMOUS_REPO" \
      --root "$AUTONOMOUS_ROOT" --format env | grep '^AUTONOMOUS_'
  else
    "$RELEASE_BIN" eval 'Autonomous.Instance.print_env()' | grep '^AUTONOMOUS_'
  fi
}

# A release evaluates runtime.exs even for `eval`, which refuses to run without
# a secret. Looking an identity up serves no HTTP, so give it a placeholder for
# that call only; `release` (which does serve) never gets one and refuses by name.
secret="${AUTONOMOUS_SECRET_KEY_BASE:-}"
if [ "$shape" = release ] \
  && { [ "$cmd" = segment ] || [ "$cmd" = identity ] || [ "$cmd" = init-session ]; } \
  && [ "${#secret}" -lt 64 ]; then
  AUTONOMOUS_SECRET_KEY_BASE="identity-lookup-only-$(printf '%064d' 0)"
  export AUTONOMOUS_SECRET_KEY_BASE
fi

identity="$(derive_identity)" \
  || die "could not derive the instance identity for $AUTONOMOUS_REPO"

if [ "$cmd" = "segment" ]; then
  # Used only by the wrapper to name the Compose project: no lock, no
  # instance.json, no VM.
  printf '%s\n' "$identity" | sed -n 's/^AUTONOMOUS_INSTANCE_SEGMENT=//p'
  exit 0
fi

if [ "$cmd" = "identity" ]; then
  # The wrapper reads segment and node name from here; it never derives them.
  printf '%s\n' "$identity"
  exit 0
fi

while IFS= read -r line; do
  [ -n "$line" ] && export "$line"
done <<EOF
$identity
EOF

# ---- 1b. init-session (feature 061): session steps only -------------------------
# Same pre-VM steps, in the same order, as an instance start; no lock, no owner record, no
# cookie, no display. The container is one-off (`run --rm`); the host holds the init lock.
if [ "$cmd" = "init-session" ]; then
  acp_adapter
  publish_credentials
  seed_cli_config
  trust_workspaces
  container_engine
  if [ "$shape" = dev ]; then
    vm_exec mix autonomous.init
  fi
  exec "$RELEASE_BIN" eval 'Autonomous.Init.Cli.main()'
fi

# ---- 2. Take the per-target lock --------------------------------------------
instance_dir="$(dirname "$AUTONOMOUS_INSTANCE_LOCK")"
mkdir -p "$instance_dir"
exec 9>"$AUTONOMOUS_INSTANCE_LOCK"
if ! flock -n 9; then
  owner="$instance_dir/instance.json"
  detail="another instance"
  if [ -f "$owner" ]; then
    detail="$(python3 - "$owner" <<'PY' 2>/dev/null || echo "another instance"
import json, sys
o = json.load(open(sys.argv[1]))
print("%s/%s since %s" % (o.get("compose_project", "?"), o.get("service", "?"), o.get("started_at", "?")))
PY
)"
  fi
  say "target $AUTONOMOUS_REPO is already served by $detail"
  exit 75
fi

# ---- 3. Owner record and cookie ------------------------------------------------
python3 - "$instance_dir/instance.json" <<'PY'
import datetime, json, os, sys
port = os.environ.get("AUTONOMOUS_HOST_PORT") or None
record = {
    "segment": os.environ["AUTONOMOUS_INSTANCE_SEGMENT"],
    "repo": os.environ["AUTONOMOUS_REPO"],
    "compose_project": os.environ.get("COMPOSE_PROJECT_NAME", ""),
    "service": os.environ.get("AUTONOMOUS_SERVICE", ""),
    "started_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "console_port": int(port) if port else None,
    "image": os.environ.get("AUTONOMOUS_IMAGE", ""),
}
# Atomic: a second instance reading the owner record mid-write must never see a
# truncated file (the kernel lock, not this file, is authoritative).
tmp = sys.argv[1] + ".tmp"
with open(tmp, "w") as f:
    json.dump(record, f, indent=2)
    f.write("\n")
os.replace(tmp, sys.argv[1])
PY

if [ ! -f "$AUTONOMOUS_COOKIE_PATH" ]; then
  (umask 077; head -c 32 /dev/urandom | base64 | tr -d '\n=+/' > "$AUTONOMOUS_COOKIE_PATH")
fi
chmod 600 "$AUTONOMOUS_COOKIE_PATH"

# ---- 3z. ACP adapter present (feature 065) ----------------------------------------
acp_adapter

# ---- 4. Publishing credentials (feature 048) ---------------------------------
# No global git config is written (no pushInsteadOf rewrite, no `gh auth setup-git`):
# the orchestrator chooses SSH-agent or HTTPS-token per git invocation
# (Autonomous.PublishAuth.command_env/3), and sessions get neither.
publish_credentials

# ---- 4b. Private copy of the host CLI config (feature 034) -----------------------
seed_cli_config

# ---- 4c. Trust the repo + worktree root for agent sessions (feature 036) ---------
trust_workspaces

# ---- 4e. Container engine: probe, sweep and advertise it (feature 046) ----------
container_engine

# ---- 5. Warnings (FR-016) --------------------------------------------------------
if [ -z "${ANTHROPIC_API_KEY:-}" ] && [ -z "${CLAUDE_CODE_OAUTH_TOKEN:-}" ] \
  && [ ! -e "$HOME/.claude.json" ]; then
  warn "no agent credentials: set ANTHROPIC_API_KEY or CLAUDE_CODE_OAUTH_TOKEN in .env, or start with --with-login"
fi
if [ -z "${ANTHROPIC_DEFAULT_OPUS_MODEL:-}" ] || [ -z "${ANTHROPIC_DEFAULT_SONNET_MODEL:-}" ]; then
  warn "ANTHROPIC_DEFAULT_OPUS_MODEL / ANTHROPIC_DEFAULT_SONNET_MODEL are unset; model aliases will not be pinned"
fi

say "instance $AUTONOMOUS_NODE_NAME serving $AUTONOMOUS_REPO"

# ---- 6. Virtual display (FR-025, opt-in) ----------------------------------------
# AUTONOMOUS_DISPLAY=1 starts Xvfb for desktop-application tests;
# AUTONOMOUS_DISPLAY_VIEWER=1 also serves it through noVNC on 6080 (the wrapper's
# --viewer publishes that on loopback only). Needs image.capabilities.desktop = true.
if [ "${AUTONOMOUS_DISPLAY:-}" = 1 ] || [ "${AUTONOMOUS_DISPLAY_VIEWER:-}" = 1 ]; then
  command -v Xvfb >/dev/null 2>&1 \
    || die "AUTONOMOUS_DISPLAY needs the desktop capability: set image.capabilities.desktop = true in .autonomous.toml"
  Xvfb :99 -screen 0 "${AUTONOMOUS_DISPLAY_SIZE:-1280x800x24}" -nolisten tcp >/dev/null 2>&1 &
  export DISPLAY=:99
  i=0
  until xdpyinfo -display :99 >/dev/null 2>&1 || [ -e /tmp/.X11-unix/X99 ]; do
    i=$((i + 1)); [ "$i" -le 50 ] || die "Xvfb did not start"; sleep 0.1
  done
  say "virtual display $DISPLAY"
  if [ "${AUTONOMOUS_DISPLAY_VIEWER:-}" = 1 ]; then
    x11vnc -display :99 -forever -shared -nopw -localhost -rfbport 5900 -quiet >/dev/null 2>&1 &
    websockify --web /usr/share/novnc 6080 localhost:5900 >/dev/null 2>&1 &
    say "display viewer on container port 6080 (vnc.html)"
  fi
fi

# ---- 7. Hand over to the VM (fd 9 stays open: the lock lives as long as it does) --
export AUTONOMOUS_INSTANCE_LOCKED="$AUTONOMOUS_INSTANCE_LOCK"
cookie="$(cat "$AUTONOMOUS_COOKIE_PATH")"

case "$cmd" in
  shell)
    vm_exec iex --sname "$AUTONOMOUS_NODE_NAME" --cookie "$cookie" -S mix
    ;;
  console)
    # Same as `mix phx.server`, spelled out so "phx.server" never appears in the
    # orchestrator's command line: agent sessions share this container and stop
    # the target's own Phoenix server with `pkill -f phx.server`, which used to
    # SIGTERM the orchestrator mid-run.
    vm_exec elixir --sname "$AUTONOMOUS_NODE_NAME" --cookie "$cookie" \
      -e 'Application.put_env(:phoenix, :serve_endpoints, true, persistent: true)' \
      -S mix run --no-halt
    ;;
  release)
    # rel/env.sh.eex turns AUTONOMOUS_NODE_NAME / AUTONOMOUS_COOKIE_PATH into
    # RELEASE_NODE / RELEASE_COOKIE.
    exec "$RELEASE_BIN" start
    ;;
esac
