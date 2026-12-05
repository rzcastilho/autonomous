#!/usr/bin/env bash
# Container smoke checks (feature 031). Run by hand from the repository root; not
# part of the default test suite. Each check prints PASS/FAIL/SKIP; exit 1 on any
# FAIL. Sections are added per user story — see
# specs/031-containerized-runtime/quickstart.md.
#
#   scripts/container-smoke.sh [us1|us2|us3|us4|us5|us6|secrets|trust|sysdeps|acp-adapter|conversation|volumes|engine|publish-auth|published-identity|target-image|capabilities|retired-flags|run-defaults|harness-routing|registries|init|init-pr] [<published ref>]
#
# The optional published reference (or SMOKE_PUBLISHED) makes the release-shaped checks (us4)
# start `scripts/autonomous release --published <ref>` instead of a local build (feature 049,
# SC-008); it needs `docker login ghcr.io` (any non-root host UID/GID since feature 050).
# Default: unchanged. `published-identity` (feature 050) needs the reference and a host
# identity other than 1000:1000; it is not part of `all`. `target-image` (feature 053) builds
# real target images (network access); it is not part of `all` either. `capabilities`
# (feature 055) builds target images with capability layers (network access); not in `all`.
# `retired-flags` (feature 064) runs every retired build/start flag against the real wrapper and
# asserts exit 2, the named file key and that nothing was created; hermetic, no image needed.
# Since 064 every capability a check needs (browsers, display, docker client, Android) is declared
# in a fixture `.autonomous.toml` and built into a target image; no build or start flag exists.
# `run-defaults` (feature 059) starts a real console with a `[run]` table; not in `all`.
# `harness-routing` (feature 066) starts a real console with a `[run.harness]` table and checks the
# catalog, the route, the readiness refusal (credential names only, never values) and the exit-2
# refusal of an unknown harness; no agent session, no cost; not in `all`.
# `registries` (feature 060) builds target images against a token-checking throwaway registry
# (needs Docker and the host bridge address); not in `all`.
# `init` (feature 061, reworked for 062) runs `scripts/autonomous init` against test/fixtures/init_target with a
# local bare remote and asserts the exit-88 refusal (no GitHub remote), with nothing created; no agent session,
# no cost; not in `all`. `init-pr` is the full flow (agent, commit, pull request) and needs a disposable repo.
#
# Needs: Docker Engine + Compose v2, the image built (scripts/autonomous build).
# Agent-auth checks (SC-011) spend a few cents and run only with SMOKE_AGENT=1.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

IMAGE="${SMOKE_IMAGE:-autonomous-dev:local}"
fails=0

pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*"; fails=$((fails + 1)); }
skip() { printf 'SKIP  %s\n' "$*"; }

check() { # check <description> <command...>
  desc="$1"
  shift
  if "$@" >/dev/null 2>&1; then pass "$desc"; else fail "$desc"; fi
}

in_image() { docker run --rm --user "$(id -u):$(id -g)" --entrypoint sh "$IMAGE" -c "$1"; }

# ---- helpers shared by the instance-level sections (US2+) ---------------------------

# Directories to remove on exit. A file, because make_target runs in a subshell.
smoke_list="$(mktemp)"
cleanup() {
  while IFS= read -r d; do [ -n "$d" ] && rm -rf "$d"; done <"$smoke_list"
  rm -f "$smoke_list"
}
trap cleanup EXIT

# A throwaway target: a git repo with an `origin`, so its identity is remote-derived.
make_target() { # make_target <name> -> prints path
  d="$(mktemp -d)/$1"
  mkdir -p "$d"
  dirname "$d" >>"$smoke_list"
  git -C "$d" init -q -b main
  git -C "$d" -c user.name=smoke -c user.email=smoke@example.com commit -q --allow-empty -m init
  # Feature 052: every start needs a committed target file.
  printf 'version = 1\n' >"$d/.autonomous.toml"
  git -C "$d" add .autonomous.toml
  git -C "$d" -c user.name=smoke -c user.email=smoke@example.com commit -q -m "target file"
  git -C "$d" remote add origin "https://example.invalid/smoke/$1.git"
  printf '%s\n' "$d"
}

# Feature 064: capabilities come only from the target file. Rewrite $1's committed file with the
# given `[image.capabilities]` lines (for example 'docker = true').
declare_caps() { # declare_caps <target> <line>...
  dc_t="$1"; shift
  { printf 'version = 1\n\n[image.capabilities]\n'; printf '%s\n' "$@"; } >"$dc_t/.autonomous.toml"
  git -C "$dc_t" add .autonomous.toml
  git -C "$dc_t" -c user.name=smoke -c user.email=smoke@example.com commit -q -m "capabilities: $*"
}

# Evaluate an Elixir expression in the release of target $t and print its inspected value.
# `rpc` prints nothing for a bare expression and Compose lines can trail the output, so the
# expression is wrapped in IO.inspect and Compose "Container ..." lines are dropped.
rpc_val() { # rpc_val <expr>
  scripts/autonomous rpc --target "$t" "IO.inspect($1)" 2>&1 | grep -v '^ Container' | tail -n1
}

# Feed one-line Elixir statements to the operator shell of a target (no TTY).
# iex needs a terminal to read statements, so the wrapper runs under `script` (a PTY),
# fed through a FIFO. Input is held back until the banner appears (`docker run -t`
# flushes anything typed while the image compiles and the VM boots) and dropped
# when the session dies first (e.g. exit 75), so a refused start never hangs.
pty_feed() { # pty_feed <wrapper args> <outfile> <code> [hold]
  fifo="$(mktemp -u)"
  mkfifo "$fifo"
  timeout 1000 script -qec "scripts/autonomous $1" /dev/null <"$fifo" >"$2" 2>&1 &
  spid=$!
  exec 8>"$fifo"
  waited=0
  until grep -q 'Interactive Elixir' "$2" 2>/dev/null || ! kill -0 "$spid" 2>/dev/null || [ "$waited" -ge 900 ]; do
    sleep 1
    waited=$((waited + 1))
  done
  if kill -0 "$spid" 2>/dev/null; then
    sleep 2
    printf '%s\n' "$3" >&8
  fi
  # A remote console does not end on EOF: give the output a moment, then end it.
  if [ -n "${PTY_LINGER:-}" ] && kill -0 "$spid" 2>/dev/null; then
    sleep "$PTY_LINGER"
    kill "$spid" 2>/dev/null
  fi
  # Closing the FIFO ends the session; a holder keeps it open until it exits.
  [ -n "${4:-}" ] && wait "$spid" 2>/dev/null
  exec 8>&-
  wait "$spid" 2>/dev/null
  rm -f "$fifo"
}

iex_feed() { # iex_feed <target> <port> <outfile> <code> [hold]
  # SMOKE_LOGIN (e.g. --with-login) is passed through so a real `claude` session is logged in.
  pty_feed "shell --target $1 --port $2 ${SMOKE_LOGIN:-}" "$3" "$4" "${5:-}"
}

iex_eval() { # iex_eval <target> <port> <code>
  out="$(mktemp)"
  iex_feed "$1" "$2" "$out" "$(printf '%s\n:init.stop()' "$3")"
  tr -d '\r' <"$out"
  rm -f "$out"
}

free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'
}

instance_dir_of() { # instance_dir_of <target> -> state dir for its segment
  seg="$(AUTONOMOUS_REPO="$1" AUTONOMOUS_ROOT="$HOME/.autonomous" \
    mise exec -- mix autonomous.instance --repo "$1" --root "$HOME/.autonomous" --format segment 2>/dev/null)"
  printf '%s/.autonomous/instances/%s\n' "$HOME" "$seg"
}

purge_target() { # purge_target <target>: remove containers, volumes and state of a smoke target
  scripts/autonomous stop --target "$1" --purge >/dev/null 2>&1 || true
  rm -rf "$(instance_dir_of "$1")"
}

us1() {
  echo "== US1: operator runs the orchestrator only inside a container =="

  docker image inspect "$IMAGE" >/dev/null 2>&1 \
    || { fail "image $IMAGE exists (run scripts/autonomous build)"; return; }

  # SC-003: a host start is refused, and nothing is written to the state root.
  tmp_root="$(mktemp -d)"
  out="$(AUTONOMOUS_ROOT="$tmp_root" mise exec -- mix run -e ':ok' 2>&1)"
  rc=$?
  if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q 'refuses to start outside its container'; then
    pass "host start is refused with the contract message"
  else
    fail "host start is refused with the contract message (rc=$rc)"
  fi
  if [ -z "$(ls -A "$tmp_root")" ]; then
    pass "refused host start wrote no instances/ or mnesia"
  else
    fail "refused host start wrote into the state root: $(ls "$tmp_root")"
  fi
  rm -rf "$tmp_root"

  # SC-002/SC-003: compile and test still run on the host.
  check "host mix compile works" mise exec -- mix compile
  check "host mix test works (guard/instance tests)" \
    mise exec -- mix test test/autonomous/container_guard_test.exs test/autonomous/instance_test.exs

  # SC-002: the same suite passes inside the image.
  check "in-container mix test passes" \
    scripts/autonomous test test/autonomous/container_guard_test.exs test/autonomous/instance_test.exs

  # FR-011: the agent CLI is on PATH for the container user and inside the VM.
  check "claude --version resolves as the container user" in_image 'claude --version'
  vm="$(docker run --rm --user "$(id -u):$(id -g)" -w /build --entrypoint mise "$IMAGE" \
    exec -- elixir -e 'IO.puts(System.find_executable("claude") || "MISSING")' 2>/dev/null | tail -n1)"
  case "$vm" in
    '' | MISSING) fail "System.find_executable(\"claude\") is non-nil inside the VM" ;;
    *) pass "System.find_executable(\"claude\") is non-nil inside the VM ($vm)" ;;
  esac

  # Feature 034 (US2): --with-login seeds a private ~/.claude.json from a
  # read-only seed mount. No spend; runs the real entrypoint's seed-config step.
  seed_dir="$(mktemp -d)"
  printf '{"smoke":true}\n' > "$seed_dir/valid.json"
  printf '{' > "$seed_dir/invalid.json"
  seed_run() { # seed_run <seed file> <cmd...>: run in the image with HOME=/home/autonomous
    sf="$1"
    shift
    docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp/seedhome \
      -v "$root/scripts/container-entrypoint.sh:/ep.sh:ro" \
      -v "$sf:/home/autonomous/.claude.host.json:ro" \
      --entrypoint sh "$IMAGE" -c "mkdir -p /tmp/seedhome && $*"
  }
  check "valid seed -> ~/.claude.json is a regular file, not a mount, byte-equal to the seed" \
    seed_run "$seed_dir/valid.json" \
    'sh /ep.sh seed-config && [ -f "$HOME/.claude.json" ] && [ ! -L "$HOME/.claude.json" ] && ! grep -q " $HOME/.claude.json " /proc/self/mountinfo && cmp "$HOME/.claude.json" /home/autonomous/.claude.host.json'
  inv="$(seed_run "$seed_dir/invalid.json" 'sh /ep.sh seed-config' 2>&1)"
  inv_rc=$?
  if [ "$inv_rc" -ne 0 ] && printf '%s' "$inv" | grep -q '/home/autonomous/.claude.host.json'; then
    pass "invalid seed -> entrypoint exits non-zero naming the seed path"
  else
    fail "invalid seed -> entrypoint exits non-zero naming the seed path (rc=$inv_rc): $inv"
  fi
  rm -rf "$seed_dir"

  # SC-011 / FR-012: agent auth sources. Spends money, so opt-in.
  if [ "${SMOKE_AGENT:-0}" = 1 ]; then
    prompt='reply with the single word ok'
    if [ -n "${ANTHROPIC_API_KEY:-}${CLAUDE_CODE_OAUTH_TOKEN:-}" ]; then
      check "claude -p succeeds with a token only" \
        docker run --rm --user "$(id -u):$(id -g)" -e ANTHROPIC_API_KEY -e CLAUDE_CODE_OAUTH_TOKEN \
        --entrypoint claude "$IMAGE" -p "$prompt"
    else
      skip "token-only auth (no ANTHROPIC_API_KEY / CLAUDE_CODE_OAUTH_TOKEN in this environment)"
    fi
    if [ -d "$HOME/.claude" ] && [ -f "$HOME/.claude.json" ]; then
      check "claude -p succeeds with the mounted login only" \
        docker run --rm --user "$(id -u):$(id -g)" \
        -v "$HOME/.claude:/home/autonomous/.claude" \
        -v "$HOME/.claude.json:/home/autonomous/.claude.host.json:ro" \
        -v "$root/scripts/container-entrypoint.sh:/ep.sh:ro" \
        --entrypoint sh "$IMAGE" -c 'sh /ep.sh seed-config && exec claude -p "$1"' sh "$prompt"
    else
      skip "login-only auth (no host ~/.claude login)"
    fi
    skip "both present: the CLI-reported auth source is the token (inspect 'claude auth status' by hand)"
  else
    skip "agent auth checks (set SMOKE_AGENT=1 to run; each spends a few cents)"
  fi
}

us2() {
  echo "== US2: run state survives container restarts and recreation =="

  docker image inspect "$IMAGE" >/dev/null 2>&1 \
    || { fail "image $IMAGE exists (run scripts/autonomous build)"; return; }

  # FR-018: every service pins the host part of the node name.
  hostnames="$(AUTONOMOUS_REPO=/tmp AUTONOMOUS_ROOT=/tmp AUTONOMOUS_UID=1000 AUTONOMOUS_GID=1000 \
    docker compose config --format json 2>/dev/null \
    | python3 -c 'import json,sys; d=json.load(sys.stdin)["services"]; print(all(v.get("hostname")=="autonomous" for v in d.values()), ",".join(sorted(d)))')"
  case "$hostnames" in
    True*) pass "every compose service sets hostname: autonomous (${hostnames#True })" ;;
    *) fail "every compose service sets hostname: autonomous ($hostnames)" ;;
  esac

  a="$(make_target smoke-a)"
  b="$(make_target smoke-b)"
  seg_a="$(basename "$(instance_dir_of "$a")")"
  port_a="$(free_port)"

  # SC-005: a run record written by one container is listed by the recreated one.
  write='repo = Autonomous.RepoIdentity.partition(Autonomous.Config.repo()); {:ok, id} = Autonomous.Store.Writer.open_run(repo, %{features: [%{feature_id: "001", slug: "smoke", path: "docs/breakdown/001-smoke.md", number: 1, group: :backlog, created_at: nil}], settings: %{}, scope: :ad_hoc, layout: %{}}); :ok = Autonomous.Store.Writer.close_run(Autonomous.Store.Ids.run_key(repo, id), :all_done); IO.puts("SMOKE-RUN " <> id)'
  out1="$(iex_eval "$a" "$port_a" "$write")"
  run_id="$(printf '%s\n' "$out1" | sed -n 's/^SMOKE-RUN \(r[0-9]*\).*/\1/p' | head -n1)"
  if [ -n "$run_id" ]; then pass "first container wrote run $run_id"; else fail "first container wrote a run record: $out1"; return; fi

  # Recreate from the (re)built image: --rm already removed the first container.
  list='{:ok, runs} = Autonomous.run_history(); IO.puts("SMOKE-IDS " <> Enum.map_join(runs, ",", & &1.run_id)); IO.puts("SMOKE-NODE " <> to_string(node()))'
  out2="$(iex_eval "$a" "$port_a" "$list")"
  if printf '%s' "$out2" | grep -q 'schema_node_mismatch'; then
    fail "recreated container boots without schema_node_mismatch"
  else
    pass "recreated container boots without schema_node_mismatch"
  fi
  if printf '%s' "$out2" | grep '^SMOKE-IDS' | grep -q "$run_id"; then
    pass "recreated container lists the run written before recreation"
  else
    fail "recreated container lists run $run_id: $out2"
  fi
  node1="$(printf '%s\n' "$out1" | sed -n 's/^SMOKE-NODE //p' | head -n1)"
  node2="$(printf '%s\n' "$out2" | sed -n 's/^SMOKE-NODE //p' | head -n1)"
  if [ -n "$node2" ] && { [ -z "$node1" ] || [ "$node1" = "$node2" ]; }; then
    pass "node name is stable across recreation ($node2)"
  else
    fail "node name is stable across recreation ($node1 vs $node2)"
  fi

  # FR-018a: a second instance for the same target is refused (75), naming the live one.
  hold="$(mktemp -d)"
  printf "%s\n" "$hold" >>"$smoke_list"
  port_hold="$(free_port)"
  iex_feed "$a" "$port_hold" "$hold/out" 'IO.puts("SMOKE-HELD"); Process.sleep(120_000)' hold &
  holder=$!
  waited=0
  until grep -q SMOKE-HELD "$hold/out" 2>/dev/null || [ "$waited" -ge 120 ]; do sleep 1; waited=$((waited + 1)); done
  if grep -q SMOKE-HELD "$hold/out" 2>/dev/null; then
    second="$(scripts/autonomous shell --target "$a" --port "$(free_port)" </dev/null 2>&1)"
    rc=$?
    if [ "$rc" -eq 75 ] && printf '%s' "$second" | grep -q "already served by"; then
      pass "second instance for the same target exits 75 naming the live instance"
    else
      fail "second instance for the same target exits 75 (rc=$rc): $second"
    fi

    # SC-007a: a different target runs concurrently, on a different port.
    other="$(iex_eval "$b" "$(free_port)" 'IO.puts("SMOKE-NODE " <> to_string(node()))')"
    if printf '%s' "$other" | grep -q 'SMOKE-NODE autonomous_smoke-b'; then
      pass "a different target runs concurrently with its own node"
    else
      fail "a different target runs concurrently: $other"
    fi
  else
    fail "first holder instance became ready: $(cat "$hold/out" 2>/dev/null)"
  fi
  kill "$holder" 2>/dev/null || true
  held="$(docker ps -q --filter "label=com.docker.compose.project=autonomous-$seg_a")"
  [ -n "$held" ] && docker kill $held >/dev/null 2>&1
  waited=0
  while [ -n "$(docker ps -q --filter "label=com.docker.compose.project=autonomous-$seg_a")" ] && [ "$waited" -lt 30 ]; do
    sleep 1
    waited=$((waited + 1))
  done

  # SC-006: worktrees created through the container are valid from the host.
  wt_cmd='repo = Autonomous.Config.repo(); root = Path.join(Autonomous.Config.autonomous_root(), "worktrees/smoke-wt"); File.mkdir_p!(root); {_, 0} = System.cmd("git", ["-C", repo, "worktree", "add", "-b", "smoke/wt", Path.join(root, "wt")]); IO.puts("SMOKE-WT " <> Path.join(root, "wt"))'
  out3="$(iex_eval "$a" "$(free_port)" "$wt_cmd")"
  wt="$(printf '%s\n' "$out3" | sed -n 's/^SMOKE-WT //p' | head -n1)"
  if [ -n "$wt" ] && git -C "$a" worktree list --porcelain | grep -q "worktree $wt" \
    && ! git -C "$a" worktree list --porcelain | grep -q prunable; then
    pass "container-created worktree is valid from the host (git worktree list, not prunable)"
  else
    fail "container-created worktree is valid from the host: $out3"
  fi
  rm -rf "$HOME/.autonomous/worktrees/smoke-wt"

  purge_target "$a"
  purge_target "$b"
}

http_ok() { # http_ok <port>: the console answers (any HTTP status counts)
  python3 -c '
import sys, urllib.request
try:
    urllib.request.urlopen("http://127.0.0.1:%s/" % sys.argv[1], timeout=5)
except Exception as e:
    sys.exit(0 if hasattr(e, "code") else 1)
' "$1"
}

us3() {
  echo "== US3: operator watches the run from the web console =="

  docker image inspect "$IMAGE" >/dev/null 2>&1 \
    || { fail "image $IMAGE exists (run scripts/autonomous build)"; return; }

  t="$(make_target smoke-console)"
  p="$(free_port)"

  out="$(scripts/autonomous console --target "$t" --port "$p" </dev/null 2>&1)"
  rc=$?
  if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q "console  http://127.0.0.1:$p/"; then
    pass "console starts detached and prints its loopback address"
  else
    fail "console starts detached (rc=$rc): $out"
    purge_target "$t"
    return
  fi

  check "console answers on the printed address" http_ok "$p"

  # FR-021: published on loopback only, never on every interface.
  seg_t="$(basename "$(instance_dir_of "$t")")"
  cid="$(docker ps -q --filter "label=com.docker.compose.project=autonomous-$seg_t" | head -n1)"
  binding="$(docker port "$cid" 4000/tcp 2>/dev/null | head -n1)"
  case "$binding" in
    127.0.0.1:"$p") pass "published binding is 127.0.0.1:$p (not 0.0.0.0)" ;;
    *) fail "published binding is 127.0.0.1:$p (got: ${binding:-none})" ;;
  esac

  shown="$(scripts/autonomous port --target "$t" 2>&1)"
  case "$shown" in
    *"http://127.0.0.1:$p/"*) pass "port prints the running instance's address" ;;
    *) fail "port prints the running instance's address: $shown" ;;
  esac

  # SC-007: a busy requested port is refused with 76, naming the port.
  holder_port="$(free_port)"
  python3 -c '
import socket, sys, time
s = socket.socket()
s.bind(("127.0.0.1", int(sys.argv[1])))
s.listen(1)
time.sleep(60)
' "$holder_port" &
  holder=$!
  sleep 1
  busy="$(scripts/autonomous console --target "$(make_target smoke-console-busy)" --port "$holder_port" </dev/null 2>&1)"
  rc=$?
  if [ "$rc" -eq 76 ] && printf '%s' "$busy" | grep -q "console port $holder_port is already in use on 127.0.0.1"; then
    pass "busy --port exits 76 naming the port"
  else
    fail "busy --port exits 76 (rc=$rc): $busy"
  fi
  kill "$holder" 2>/dev/null || true

  # A second start for the same target is refused (75) while the console runs.
  again="$(scripts/autonomous console --target "$t" --port "$(free_port)" </dev/null 2>&1)"
  rc=$?
  if [ "$rc" -eq 75 ] || printf '%s' "$again" | grep -q 'already served'; then
    pass "second console start for the same target is refused (75)"
  else
    fail "second console start for the same target is refused (rc=$rc): $again"
  fi

  echo "NOTE  second-machine reachability (SC-007) stays manual: see quickstart.md section 4"

  purge_target "$t"
}

RELEASE_IMAGE="autonomous-release:local"

us4() {
  echo "== US4: self-contained release image =="

  if [ -n "$published_args" ]; then
    # Published run (SC-008): no local build is needed; the wrapper pulls the reference.
    skip "local-image checks (running the published reference $published_ref)"
    RELEASE_IMAGE="${AUTONOMOUS_REGISTRY:-ghcr.io/rzcastilho}/autonomous-release:$published_ref"
    docker pull "$RELEASE_IMAGE" >/dev/null 2>&1 \
      || { fail "published image $RELEASE_IMAGE can be pulled (docker login ghcr.io?)"; return; }
  else
    docker image inspect "$RELEASE_IMAGE" >/dev/null 2>&1 \
      || { fail "image $RELEASE_IMAGE exists (run scripts/autonomous build --release)"; return; }
    docker image inspect "$IMAGE" >/dev/null 2>&1 \
      || { fail "image $IMAGE exists (run scripts/autonomous build)"; return; }
  fi

  # FR-002: no build toolchain at runtime.
  absent="$(docker run --rm --entrypoint sh "$RELEASE_IMAGE" -c \
    'for b in mise mix elixir; do command -v $b >/dev/null 2>&1 && echo "$b"; done; test -d /workspace && echo workspace; find /app /opt -name "*.ex" 2>/dev/null | head -n1')"
  if [ -z "$absent" ]; then pass "release image has no mise/mix/elixir and no sources"; else fail "release image has no toolchain: $absent"; fi

  t="$(make_target smoke-release)"
  p="$(free_port)"
  state="$(mktemp -d)"
  printf '%s\n' "$state" >>"$smoke_list"

  # FR-022: without a secret the release refuses, naming the variable. Run the
  # image directly so a secret in the operator's .env cannot leak into the check.
  out="$(docker run --rm --hostname autonomous --user "$(id -u):$(id -g)" \
    -e AUTONOMOUS_REPO="$t" -e AUTONOMOUS_ROOT="$state" -v "$t:$t" -v "$state:$state" \
    "$RELEASE_IMAGE" release 2>&1)"
  rc=$?
  if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q 'AUTONOMOUS_SECRET_KEY_BASE'; then
    pass "release refuses without AUTONOMOUS_SECRET_KEY_BASE, naming it"
  else
    fail "release refuses without AUTONOMOUS_SECRET_KEY_BASE (rc=$rc): $out"
  fi

  if [ -z "$(command -v openssl)" ]; then fail "openssl available to generate a secret"; return; fi
  AUTONOMOUS_SECRET_KEY_BASE="$(openssl rand -base64 48)"
  export AUTONOMOUS_SECRET_KEY_BASE

  # shellcheck disable=SC2086
  out="$(scripts/autonomous release --target "$t" --port "$p" $published_args </dev/null 2>&1)"
  rc=$?
  if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q "console ready at http://127.0.0.1:$p/"; then
    pass "release starts detached and serves the console"
  else
    fail "release starts detached and serves the console (rc=$rc): $out"
    unset AUTONOMOUS_SECRET_KEY_BASE
    purge_target "$t"
    return
  fi
  check "release console answers on the printed address" http_ok "$p"

  # SC-008: remote console attaches, a record written through it survives a restart.
  write='repo = Autonomous.RepoIdentity.partition(Autonomous.Config.repo()); {:ok, id} = Autonomous.Store.Writer.open_run(repo, %{features: [%{feature_id: "001", slug: "smoke", path: "docs/breakdown/001-smoke.md", number: 1, group: :backlog, created_at: nil}], settings: %{}, scope: :ad_hoc, layout: %{}}); :ok = Autonomous.Store.Writer.close_run(Autonomous.Store.Ids.run_key(repo, id), :all_done); IO.puts("SMOKE-RUN " <> id <> " " <> to_string(node()))'
  out="$(remote_eval "$t" "$write")"
  line="$(printf '%s\n' "$out" | sed -n 's/^SMOKE-RUN //p' | head -n1)"
  run_id="${line%% *}"
  case "$line" in
    r[0-9]*" autonomous_smoke-release"*) pass "remote console attaches to the release node ($line)" ;;
    *) fail "remote console attaches to the release node: $out" ;;
  esac

  seg="$(basename "$(instance_dir_of "$t")")"
  AUTONOMOUS_REPO="$t" AUTONOMOUS_ROOT="$HOME/.autonomous" AUTONOMOUS_UID="$(id -u)" AUTONOMOUS_GID="$(id -g)" \
    AUTONOMOUS_HOST_PORT="$p" docker compose -p "autonomous-$seg" -f compose.yaml restart release >/dev/null 2>&1
  waited=0
  until http_ok "$p" || [ "$waited" -ge 300 ]; do sleep 2; waited=$((waited + 2)); done
  if http_ok "$p"; then pass "release serves the console again after a restart"; else fail "release serves the console again after a restart"; fi

  out="$(remote_eval "$t" '{:ok, runs} = Autonomous.run_history(); IO.puts("SMOKE-IDS " <> Enum.map_join(runs, ",", & &1.run_id))')"
  if [ -n "$run_id" ] && printf '%s\n' "$out" | grep '^SMOKE-IDS' | grep -q "$run_id"; then
    pass "history survives a restart with no node mismatch"
  else
    fail "history survives a restart (run $run_id): $out"
  fi

  unset AUTONOMOUS_SECRET_KEY_BASE
  purge_target "$t"
}

remote_eval() { # remote_eval <target> <code>
  out="$(mktemp)"
  PTY_LINGER=5 pty_feed "remote --target $1" "$out" "$2"
  tr -d '\r' <"$out"
  rm -f "$out"
}

# ---- US5 / US6: opt-in testing capabilities (SC-009, FR-023) -------------------------
# These build their own throwaway tags (never autonomous-dev:local), so the
# default image is not replaced. `us5` downloads three browser engines and is slow
# on a cold cache; `us6` downloads the Android SDK and one system image (GBs).
# Builds a target image on the local base ($IMAGE) from a fixture file that declares the given
# capabilities; prints the image tag (feature 064: there are no build flags).
build_caps() { # build_caps <name> <image.capabilities line>...
  bc_name="$1"; shift
  bc_t="$(make_target "$bc_name")"
  declare_caps "$bc_t" "$@"
  python3 scripts/target_image.py ensure --repo "$bc_t" --segment "smoke-$bc_name-$$" \
    --base "$IMAGE" --state-root "${SMOKE_STATE_ROOT:-$HOME/.autonomous}" 2>/dev/null
}

us5() {
  echo "== US5: web and desktop capabilities"
  off="$IMAGE"

  # No capability: the local base itself carries none (feature 064).
  pass "the local base image is the no-capability image"
  for bin in xvfb-run xdotool x11vnc import; do
    if docker run --rm --entrypoint sh "$off" -c "command -v $bin" >/dev/null 2>&1; then
      fail "default image has no $bin"
    else
      pass "default image has no $bin"
    fi
  done
  if docker run --rm --entrypoint sh "$off" -c 'ls /opt/ms-playwright/* >/dev/null 2>&1 || command -v emulator >/dev/null 2>&1'; then
    fail "default image has no browsers and no emulator"
  else
    pass "default image has no browsers and no emulator"
  fi

  if on="$(build_caps us5-webdesktop 'web = { playwright = "1.49.1" }' 'desktop = true')" && [ -n "$on" ]; then
    pass "target image builds with web and desktop declared in .autonomous.toml"
  else
    fail "target image builds with web and desktop declared in .autonomous.toml"
    return
  fi

  # Offline: --network none proves no download is attempted. Run as the operator's
  # uid, the way a session runs. chromiumSandbox:false needs no extra privilege.
  js='const pw=require("playwright");(async()=>{for(const [n,t] of [["chromium",pw.chromium],["firefox",pw.firefox],["webkit",pw.webkit]]){const b=await t.launch(n==="chromium"?{chromiumSandbox:false}:{});const p=await b.newPage();await p.setContent("<title>ok</title>");if(await p.title()!=="ok")process.exit(1);await b.close();console.log("ENGINE-OK "+n);}})().catch(e=>{console.error(e);process.exit(1)})'
  out="$(docker run --rm --network none --shm-size=1gb --user "$(id -u):$(id -g)" -e HOME=/tmp --entrypoint node "$on" -e "$js" 2>&1)"
  for engine in chromium firefox webkit; do
    case "$out" in
      *"ENGINE-OK $engine"*) pass "playwright $engine runs a page offline" ;;
      *) fail "playwright $engine runs a page offline: $(printf '%s' "$out" | tail -n2)" ;;
    esac
  done

  out="$(docker run --rm --network none --user "$(id -u):$(id -g)" -e HOME=/tmp --entrypoint sh "$on" -c \
    'xvfb-run -a sh -c "xdotool mousemove 10 10 click 1 && import -window root /tmp/shot.png" && test -s /tmp/shot.png && echo SHOT-OK' 2>&1)"
  case "$out" in
    *SHOT-OK*) pass "desktop: click + screenshot written under a virtual display" ;;
    *) fail "desktop: click + screenshot written: $(printf '%s' "$out" | tail -n2)" ;;
  esac
}

us6() {
  echo "== US6: Android capability"
  if img="$(build_caps us6-android 'android = true')" && [ -n "$img" ]; then
    pass "target image builds with android declared in .autonomous.toml"
  else
    fail "target image builds with android declared in .autonomous.toml"
    return
  fi

  run_emu() { docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp "$@" --entrypoint android-emulator "$img"; }

  # Neither kvm nor a host adb: the message names both options.
  out="$(run_emu 2>&1)"; code=$?
  if [ "$code" -ne 0 ] && printf '%s' "$out" | grep -qi 'in-container emulator' && printf '%s' "$out" | grep -qi 'host adb'; then
    pass "no device: non-zero exit naming the emulator and host-adb options"
  else
    fail "no device: expected non-zero exit naming both options (exit $code): $out"
  fi

  if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
    if run_emu -e ANDROID_BOOT_TIMEOUT=180 --device /dev/kvm --group-add "$(stat -c '%g' /dev/kvm)" >/dev/null 2>&1; then
      pass "emulator boots with /dev/kvm"
    else
      fail "emulator boots with /dev/kvm"
    fi
  else
    skip "emulator boot (no usable /dev/kvm on this host)"
  fi

  if command -v adb >/dev/null 2>&1 && adb devices 2>/dev/null | sed 1d | grep -q 'device$'; then
    if run_emu --add-host host.docker.internal:host-gateway -e ADB_SERVER_SOCKET=tcp:host.docker.internal:5037 >/dev/null 2>&1; then
      pass "host adb fallback reaches the host device"
    else
      fail "host adb fallback reaches the host device (run 'adb -a nodaemon server' on the host)"
    fi
  else
    skip "host adb fallback (no host adb with an attached device)"
  fi
}

secrets() {
  echo "== Secrets: image layers, saved image and tracked files hold no operator secret"
  # 048: GH_TOKEN is a candidate value here only so a leaked copy is found; sessions no
  # longer receive it at all (conversation and publish-auth prove its absence).
  # Candidate values: local .env plus the credential variables of this shell. Never printed.
  vals="$(mktemp)"
  {
    [ -f .env ] && sed -n 's/^[A-Za-z_][A-Za-z0-9_]*=//p' .env
    printf '%s\n' "${ANTHROPIC_API_KEY:-}" "${CLAUDE_CODE_OAUTH_TOKEN:-}" "${GH_TOKEN:-}" "${GITHUB_TOKEN:-}"
  } | sed -e 's/^["'\'']//' -e 's/["'\'']$//' | awk 'length($0) >= 8' | sort -u >"$vals"
  if [ ! -s "$vals" ]; then
    skip "secret scan (no .env values or credential variables of length >= 8 to look for)"
    rm -f "$vals"
    return
  fi
  pass "scanning for $(wc -l <"$vals" | tr -d ' ') candidate secret value(s)"

  if docker history --no-trunc "$IMAGE" 2>/dev/null | grep -qFf "$vals"; then
    fail "docker history --no-trunc leaks a secret value"
  else
    pass "docker history --no-trunc is clean"
  fi

  saved="$(mktemp -d)"
  if docker save "$IMAGE" 2>/dev/null | tar -x -C "$saved" 2>/dev/null; then
    if grep -rqFf "$vals" "$saved" 2>/dev/null; then
      fail "saved image layers leak a secret value"
    else
      pass "saved image layers are clean"
    fi
  else
    fail "docker save $IMAGE"
  fi
  rm -rf "$saved"

  if git grep -qFf "$vals" -- . ':!.env' 2>/dev/null; then
    fail "tracked files leak a secret value (git grep)"
  else
    pass "tracked files are clean (git grep)"
  fi
  rm -f "$vals"
}

# Feature 036: container workspace trust. Runs the real entrypoint's trust-config
# step in the image against throwaway HOMEs. No spend except the SMOKE_AGENT check.
trust() {
  echo "== Trust: the container trusts exactly the repo and worktree root (feature 036)"
  td="$(mktemp -d)"
  echo "$td" >>"$smoke_list"
  printf '{"smoke":true,"projects":{"/third/path":{"hasTrustDialogAccepted":true,"allowedTools":["Bash"]}}}\n' >"$td/seed.json"
  printf '{' >"$td/invalid.json"
  host_sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
  trust_run() { # trust_run <seed file> <cmd...>: HOME=/tmp/th, repo /tmp/r, root /tmp/wt
    sf="$1"
    shift
    docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp/th \
      -e AUTONOMOUS_REPO=/tmp/r -e AUTONOMOUS_WORKTREE_ROOT=/tmp/wt \
      -v "$root/scripts/container-entrypoint.sh:/ep.sh:ro" \
      -v "$sf:/home/autonomous/.claude.host.json:ro" \
      --entrypoint sh "$IMAGE" -c "mkdir -p /tmp/th /tmp/r && $*"
  }
  dump='python3 -c "import json,os;c=json.load(open(os.environ[\"HOME\"]+\"/.claude.json\"));print(sorted(c[\"projects\"]))"'

  before="$(host_sha "$td/seed.json")"
  out="$(trust_run "$td/seed.json" "sh /ep.sh trust-config && $dump" 2>/dev/null | tail -1)"
  if [ "$out" = "['/third/path', '/tmp/r', '/tmp/wt']" ]; then
    pass "exact trusted set: the seeded path plus repo and worktree root, no ancestors"
  else
    fail "exact trusted set (got: $out)"
  fi
  [ "$before" = "$(host_sha "$td/seed.json")" ] \
    && pass "host seed file sha256 unchanged" || fail "host seed file sha256 unchanged"

  check "seeded keys preserved (smoke, third-path allowedTools)" \
    trust_run "$td/seed.json" \
    'sh /ep.sh trust-config && python3 -c "import json,os;c=json.load(open(os.environ[\"HOME\"]+\"/.claude.json\"));assert c[\"smoke\"] is True and c[\"projects\"][\"/third/path\"][\"allowedTools\"]==[\"Bash\"]"'

  for n in 1 2 5; do
    check "idempotent across $n run(s): bytes identical after the first" \
      trust_run "$td/seed.json" \
      "sh /ep.sh trust-config && h=\$(sha256sum \"\$HOME/.claude.json\") && i=1 && while [ \$i -lt $n ]; do rm -f /tmp/nope; sh /ep.sh trust-config; i=\$((i+1)); done && [ \"\$h\" = \"\$(sha256sum \"\$HOME/.claude.json\")\" ]"
  done

  # An invalid config (not the seed) must be refused and left byte-identical.
  inv="$(docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp/th \
    -e AUTONOMOUS_REPO=/tmp/r -e AUTONOMOUS_WORKTREE_ROOT=/tmp/wt \
    -v "$root/scripts/container-entrypoint.sh:/ep.sh:ro" \
    --entrypoint sh "$IMAGE" -c 'mkdir -p /tmp/th /tmp/r && printf "{" > "$HOME/.claude.json" && sh /ep.sh trust-config; echo "rc=$? $(cat "$HOME/.claude.json")"' 2>&1)"
  if printf '%s' "$inv" | grep -q '\.claude\.json' && printf '%s' "$inv" | grep -q 'rc=1 {$'; then
    pass "invalid config refused, named, and left byte-identical"
  else
    fail "invalid config refused: $inv"
  fi

  if [ "${SMOKE_AGENT:-0}" = 1 ]; then
    scratch="$(make_target trust-agent)"
    mkdir -p "$scratch/.claude"
    printf '{"permissions":{"allow":["Bash(echo:*)"]}}\n' >"$scratch/.claude/settings.json"
    git -C "$scratch" add -A && git -C "$scratch" -c user.name=smoke -c user.email=smoke@example.com commit -q -m settings
    err="$(docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp/th -e ANTHROPIC_API_KEY -e CLAUDE_CODE_OAUTH_TOKEN \
      -e AUTONOMOUS_REPO=/work -e AUTONOMOUS_WORKTREE_ROOT=/tmp/wt \
      -v "$root/scripts/container-entrypoint.sh:/ep.sh:ro" -v "$scratch:/work" -w /work \
      --entrypoint sh "$IMAGE" -c 'mkdir -p /tmp/th && sh /ep.sh trust-config 2>/dev/null; claude -p "reply ok" 2>&1 >/dev/null' 2>&1)"
    if printf '%s' "$err" | grep -q 'has not been trusted'; then
      fail "trusted workspace still warns: $err"
    else
      pass "claude -p in a trusted workspace prints no untrusted warning"
    fi
  else
    skip "agent trust check (set SMOKE_AGENT=1)"
  fi
}

# Default packages (scripts/apt/base-packages); declared packages (`image.apt`) are built into the
# target image, not the base (feature 064). The image has no sudo (feature 063).
# SMOKE_IMAGE=autonomous-release:local checks the release image the same way.
sysdeps() {
  echo "== System packages and no sudo (features 037, 063)"
  ep="$root/scripts/container-entrypoint.sh"
  sd() { docker run --rm --user "$(id -u):$(id -g)" -v "$ep:/ep.sh:ro" --entrypoint sh "$IMAGE" -c "$1"; }

  if sd 'test -f /etc/autonomous/base-apt-packages' >/dev/null 2>&1; then
    for pkg in $(sd 'grep -Ev "^[[:space:]]*(#|$)" /etc/autonomous/base-apt-packages'); do
      check "default package installed: $pkg" sd "dpkg -s '$pkg'"
    done
  else
    fail "no /etc/autonomous/base-apt-packages (image predates scripts/apt/base-packages)"
  fi

  check "no extra-package record in the base (feature 064)" sh -c "! docker run --rm --entrypoint sh '$IMAGE' -c 'test -e /etc/autonomous/apt-packages'"

  check "no sudo in the image (feature 063)" sh -c "! docker run --rm --entrypoint sh '$IMAGE' -c 'command -v sudo'"
}

# Feature 065: the ACP adapter jido_harness v3 spawns is in the image and the entrypoint
# step reports it (and refuses an image without it).
acp_adapter() {
  echo "== ACP adapter present (feature 065)"
  ep="$root/scripts/container-entrypoint.sh"
  check "claude-agent-acp on PATH" docker run --rm --entrypoint sh "$IMAGE" -c 'command -v claude-agent-acp'
  check "entrypoint acp-adapter step passes" docker run --rm --user "$(id -u):$(id -g)" -v "$ep:/ep.sh:ro" --entrypoint sh "$IMAGE" -c 'sh /ep.sh acp-adapter'
  # Mask the adapter with a non-executable file (it lives in /usr/bin beside `id`, `tr`, ...,
  # so an overridden PATH would break the entrypoint before the check runs).
  check "entrypoint refuses when the adapter is missing" bash -c 'out="$(docker run --rm --user "$1" -v "$2:/ep.sh:ro" -v /dev/null:/usr/bin/claude-agent-acp:ro --entrypoint sh "$3" -c "sh /ep.sh acp-adapter" 2>&1)"; rc=$?; [ "$rc" -ne 0 ] && printf "%s" "$out" | grep -q "claude-agent-acp is not installed"' _ "$(id -u):$(id -g)" "$ep" "$IMAGE"
}

# Feature 040: conversation masking and permissions. Pure check (host mise) of the
# credential mask against throwaway values (no spend); quickstart 2 step 6 covers a
# real session that echoes $GH_TOKEN / $CLAUDE_CODE_OAUTH_TOKEN.
conversation() {
  echo "== Conversation: credential values are masked, files are owner-only (feature 040)"
  out="$(GH_TOKEN=smoke-gh-token-123456 CLAUDE_CODE_OAUTH_TOKEN=smoke-oauth-token-654321 \
    mise exec -- mix run --no-start -e '
      pairs = Autonomous.CredentialMask.pairs()
      IO.puts(Autonomous.CredentialMask.mask("echo smoke-gh-token-123456 smoke-oauth-token-654321", pairs))' 2>&1)"
  case "$out" in
    *"[masked:GH_TOKEN]"*"[masked:CLAUDE_CODE_OAUTH_TOKEN]"*) pass "GH_TOKEN and CLAUDE_CODE_OAUTH_TOKEN values are masked" ;;
    *) fail "mask did not replace both credential values: $out" ;;
  esac
  case "$out" in
    *smoke-gh-token-123456*|*smoke-oauth-token-654321*) fail "a raw credential value survived masking" ;;
    *) pass "no raw credential value survives" ;;
  esac
  # 048: the boot capture removes GH_TOKEN from the VM environment, so a session cannot
  # echo it; the value stays reachable to the orchestrator's own git/gh calls only.
  absent="$(GH_TOKEN=smoke-gh-token-123456 GITHUB_TOKEN=smoke-gh-token-654321 \
    mise exec -- mix run --no-start -e '
      IO.puts("GH_TOKEN=" <> inspect(System.get_env("GH_TOKEN")) <> " GITHUB_TOKEN=" <> inspect(System.get_env("GITHUB_TOKEN")))' 2>&1)"
  case "$absent" in
    *'GH_TOKEN=nil GITHUB_TOKEN=nil'*) pass "GH_TOKEN and GITHUB_TOKEN are absent from the VM environment (sessions inherit nothing)" ;;
    *) fail "a publishing token is still in the VM environment: $absent" ;;
  esac
  root="${AUTONOMOUS_TRANSCRIPT_ROOT:-$HOME/.autonomous/transcripts}"
  if [ -d "$root" ]; then
    bad="$(find "$root" -path '*/conversations/*' \( -type f ! -perm 600 -o -type d ! -perm 700 \) 2>/dev/null | head -1)"
    if [ -n "$bad" ]; then fail "conversation path is not owner-only: $bad"; else pass "saved conversations are owner-only (0600/0700)"; fi
  else
    skip "permission scan (no transcript root at $root)"
  fi
}

# Feature 048: publishing credentials. Hand-run; needs a host SSH agent for the forwarded
# checks (skipped without one) and network for the host-key refusal check. Throwaway
# containers only: nothing is written to the operator's agent, keys or gh login.
publish_auth() {
  echo "== Publish-auth: SSH agent forwarding, pinned host keys, read-only gh login (feature 048)"
  ep="$root/scripts/container-entrypoint.sh"
  sock="/run/autonomous/ssh-agent.sock"

  # 1. The forwarded agent socket works inside the container.
  if [ -n "${SSH_AUTH_SOCK:-}" ] && [ -S "$SSH_AUTH_SOCK" ]; then
    if docker run --rm --user "$(id -u):$(id -g)" -v "$SSH_AUTH_SOCK:$sock" -e "SSH_AUTH_SOCK=$sock" \
      --entrypoint sh "$IMAGE" -c 'ssh-add -l >/dev/null; [ $? -le 1 ]'; then
      pass "the forwarded agent socket answers ssh-add -l"
    else
      fail "ssh-add -l failed against the forwarded socket"
    fi

    # 2. No private key material exists in the container.
    keys="$(docker run --rm --user "$(id -u):$(id -g)" -v "$SSH_AUTH_SOCK:$sock" -e "SSH_AUTH_SOCK=$sock" \
      --entrypoint sh "$IMAGE" -c '
        find / -xdev -path /opt/mise -prune -o \( -name "id_rsa" -o -name "id_ed25519" -o -name "id_ecdsa" -o -name "id_dsa" \) -print 2>/dev/null
        grep -rl "PRIVATE KEY" /home /root /etc/ssh /run 2>/dev/null' | head -3)"
    if [ -z "$keys" ]; then pass "no private key file in the container"; else fail "private key material found: $keys"; fi
  else
    skip "agent forwarding checks (no host SSH agent: SSH_AUTH_SOCK unset or not a socket)"
  fi

  # 3. The pinned host keys carry GitHub's published fingerprints.
  fps="$(in_image 'ssh-keygen -lf /etc/ssh/github_known_hosts' 2>/dev/null)"
  for fp in \
    'SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU' \
    'SHA256:p2QAMXNIC1TJYWeIOttrVc98/R1BUFWu3/LiyKgUfQM' \
    'SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s'; do
    case "$fps" in
      *"$fp"*) pass "pinned host key $fp" ;;
      *) fail "pinned host key fingerprint missing: $fp" ;;
    esac
  done

  # 4. A wrong host key is refused, never prompted for.
  out="$(docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp/th --entrypoint sh "$IMAGE" -c '
    mkdir -p /tmp/th && ssh-keygen -q -t ed25519 -N "" -f /tmp/th/k &&
    echo "github.com $(cut -d" " -f1,2 /tmp/th/k.pub)" >/tmp/th/bogus &&
    timeout 20 ssh -T -o GlobalKnownHostsFile=/tmp/th/bogus git@github.com </dev/null' 2>&1)"
  case "$out" in
    *"Host key verification failed"*|*"REMOTE HOST IDENTIFICATION HAS CHANGED"*) pass "a wrong host key is refused without a prompt" ;;
    *"Could not resolve"*|*"timed out"*|*"Network is unreachable"*|*"Connection refused"*) skip "host-key refusal (no network to github.com)" ;;
    *) fail "ssh -T with a wrong host key was not refused: $out" ;;
  esac

  # 5. The entrypoint writes no global git URL rewrite.
  urls="$(docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp/th -v "$ep:/ep.sh:ro" --entrypoint sh "$IMAGE" -c '
    mkdir -p /tmp/th; sh /ep.sh publish-credentials >/dev/null 2>&1
    git config --global --get-regexp url' 2>/dev/null)"
  if [ -z "$urls" ]; then pass "git config --global holds no url rewrite"; else fail "global git url config present: $urls"; fi

  # 6. The gh login mount is read-only and the host files stay untouched.
  gh_dir="${GH_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/gh}"
  if [ -f "$gh_dir/hosts.yml" ]; then
    before="$(stat -c '%Y' "$gh_dir/hosts.yml" 2>/dev/null || stat -f '%m' "$gh_dir/hosts.yml")"
    if docker run --rm --user "$(id -u):$(id -g)" -v "$gh_dir:/run/autonomous/gh:ro" --entrypoint sh "$IMAGE" \
      -c 'touch /run/autonomous/gh/x 2>/dev/null'; then
      fail "the gh login mount is writable"
    else
      pass "the gh login mount is read-only"
    fi
    after="$(stat -c '%Y' "$gh_dir/hosts.yml" 2>/dev/null || stat -f '%m' "$gh_dir/hosts.yml")"
    if [ "$before" = "$after" ]; then pass "host hosts.yml mtime unchanged"; else fail "host hosts.yml was modified"; fi
  else
    skip "gh login mount checks (no $gh_dir/hosts.yml on the host)"
  fi

  # 7. The engine sidecar never sees either overlay's mounts.
  cfg="$(AUTONOMOUS_REPO=/tmp/r AUTONOMOUS_ROOT=/tmp/ro AUTONOMOUS_SSH_AGENT_SOCK=/tmp/s AUTONOMOUS_GH_CONFIG_DIR=/tmp/g \
    docker compose -f compose.yaml -f compose.engine.yaml -f compose.ssh-agent.yaml -f compose.gh-login.yaml \
    config --format json 2>/dev/null)"
  if [ -z "$cfg" ]; then
    skip "engine mount check (compose config unavailable)"
  elif printf '%s' "$cfg" | python3 -c '
import json, sys
svc = json.load(sys.stdin)["services"].get("engine", {})
bad = [v for v in svc.get("volumes", []) if "/run/autonomous" in json.dumps(v)]
sys.exit(1 if bad or "SSH_AUTH_SOCK" in svc.get("environment", {}) else 0)'; then
    pass "the engine service has no /run/autonomous mounts and no agent variable"
  else
    fail "the engine service carries an agent or gh-login mount"
  fi
}

# Feature 041 / 058: user-defined persistent volumes. Hand-run; the declaration is the
# [[volume]] table of the target's .autonomous.toml (058). A temp XDG_CONFIG_HOME holds only the
# retired host volumes.toml, for the refusal check, so the operator's real one is never touched. Needs `make`
# in the image for the build-persistence check. SMOKE_AGENT=1 adds one real `claude`
# session; SMOKE_SKIP_REBUILD=1 skips the image rebuild check.
volumes() {
  echo "== User-defined volumes (feature 041) =="
  XDG_CONFIG_HOME="$(mktemp -d)"
  export XDG_CONFIG_HOME
  printf '%s\n' "$XDG_CONFIG_HOME" >>"$smoke_list"
  parent=/var/lib/autonomous/volumes

  vol_segment() { basename "$(instance_dir_of "$1")"; }
  vol_host_file() { printf '%s/autonomous/targets/%s/volumes.toml' "$XDG_CONFIG_HOME" "$(vol_segment "$1")"; }
  vol_write() { # vol_write <target> <toml>: replace the target file with version 1 + <toml>
    printf 'version = 1\n\n%s\n' "$2" >"$1/.autonomous.toml"
    git -C "$1" add .autonomous.toml
    git -C "$1" -c user.name=smoke -c user.email=smoke@example.com commit -q --allow-empty -m "volumes"
  }
  vol_count() { # vol_count <segment>: user volumes of the segment
    docker volume ls -q --filter label=dev.autonomous.kind=user-volume \
      --filter "label=dev.autonomous.segment=$1" | wc -l | tr -d ' '
  }
  vol_eval() { iex_eval "$1" "$(free_port)" "$2"; }
  # The agent check needs a logged-in CLI: seed it from the host login (feature 034).
  if [ -n "${SMOKE_AGENT:-}" ] && [ -f "$HOME/.claude.json" ]; then
    SMOKE_LOGIN="--with-login"
    export SMOKE_LOGIN
  fi

  t="$(make_target vol-a)"
  seg="$(vol_segment "$t")"
  vol_write "$t" "[[volume]]
name = \"smoke-build\"
path = \"$parent/smoke-build\"
path_dirs = [\"$parent/smoke-build/bin\"]
[volume.env]
BUILD_DIR = \"$parent/smoke-build/obj\""

  # --- persistence across stop/start ---------------------------------------------
  out="$(vol_eval "$t" '
    b = System.fetch_env!("BUILD_DIR")
    File.mkdir_p!(b)
    File.mkdir_p!(Path.dirname(b) <> "/bin")
    File.write!(Path.dirname(b) <> "/bin/smoke-tool", "#!/bin/sh\necho smoke-tool-ok\n")
    File.chmod!(Path.dirname(b) <> "/bin/smoke-tool", 0o755)
    File.write!(b <> "/marker", "kept")
    IO.puts("VOL_BUILD_DIR=" <> b)
    IO.puts("VOL_PATH=" <> System.get_env("PATH"))
    d = Path.join(System.fetch_env!("AUTONOMOUS_WORKTREE_ROOT"), "smoke-make")
    File.mkdir_p!(d)
    File.write!(Path.join(d, "main.c"), "x")
    File.write!(Path.join(d, "Makefile"), "$(BUILD_DIR)/out.o: main.c\n\tcp main.c $@\n")
    {o, s} = System.cmd("make", [], cd: d, stderr_to_stdout: true)
    IO.puts("VOL_MAKE1 status=#{s} " <> String.replace(o, "\n", "|"))')"
  case "$out" in *"VOL_BUILD_DIR=$parent/smoke-build/obj"*) pass "declared variable visible in the session" ;; *) fail "BUILD_DIR not visible: $out" ;; esac
  # erlexec prepends its own erts bin to PATH when the VM starts, so "first" means first
  # ahead of every image entry: only erts-*/bin entries may precede the volume's path dir.
  vol_path="$(printf '%s\n' "$out" | sed -n 's/^VOL_PATH=//p' | tr -d '\r' | head -1)"
  vol_lead="$(printf '%s\n' "$vol_path" | tr ':' '\n' | awk -v want="$parent/smoke-build/bin" '
    $0 == want { found = 1; exit }
    $0 !~ /\/erts-[^\/]*\/bin$/ { bad = 1 }
    END { print (found && !bad) ? "ok" : "no" }')"
  case "$vol_lead" in ok) pass "path dir is first on PATH (ahead of image entries)" ;; *) fail "PATH not prefixed: $vol_path" ;; esac
  case "$out" in *"VOL_MAKE1 status=0"*"cp "*) pass "first build compiled into the volume" ;; *) skip "make not available in the image: $out" ;; esac

  out="$(vol_eval "$t" '
    b = System.fetch_env!("BUILD_DIR")
    IO.puts("VOL_MARKER=" <> File.read!(b <> "/marker"))
    d = Path.join(System.fetch_env!("AUTONOMOUS_WORKTREE_ROOT"), "smoke-make")
    {_, q} = System.cmd("make", ["-q"], cd: d, stderr_to_stdout: true)
    {o, _} = System.cmd("make", [], cd: d, stderr_to_stdout: true)
    IO.puts("VOL_MAKEQ status=#{q} " <> String.replace(o, "\n", "|"))')"
  case "$out" in *"VOL_MARKER=kept"*) pass "marker survived stop/start (SC-001)" ;; *) fail "marker lost across restart: $out" ;; esac
  case "$out" in
    *"VOL_MAKEQ status=0"*"cp "*) fail "second build redid work" ;;
    *"VOL_MAKEQ status=0"*) pass "second build is up to date (SC-001)" ;;
    *) skip "make check not conclusive: $out" ;;
  esac

  # --- nothing leaked into the worktree or host repo (SC-002) ---------------------
  if [ -z "$(git -C "$t" status --porcelain --ignored)" ] && [ -z "$(find "$t" -name '*.o' 2>/dev/null)" ]; then
    pass "host repo shows no new or ignored files and no object files"
  else
    fail "build data leaked into the host repo: $(git -C "$t" status --porcelain --ignored)"
  fi

  # --- survives an image rebuild (FR-012) -----------------------------------------
  if [ -z "${SMOKE_SKIP_REBUILD:-}" ]; then
    scripts/autonomous build >/dev/null 2>&1 || fail "image rebuild failed"
    out="$(vol_eval "$t" 'IO.puts("VOL_AFTER_REBUILD=" <> File.read!(System.fetch_env!("BUILD_DIR") <> "/marker"))')"
    case "$out" in *"VOL_AFTER_REBUILD=kept"*) pass "volume survived an image rebuild" ;; *) fail "volume lost across rebuild: $out" ;; esac
  else
    skip "image rebuild check (SMOKE_SKIP_REBUILD set)"
  fi

  # --- a real agent session sees the variable and the PATH dir (FR-014) -----------
  if [ -n "${SMOKE_AGENT:-}" ]; then
    out="$(vol_eval "$t" '
      {o, _} = System.cmd("claude", ["-p", "--dangerously-skip-permissions",
        "Run in Bash: printenv BUILD_DIR; smoke-tool. Reply with exactly their output."], stderr_to_stdout: true)
      IO.puts("VOL_AGENT=" <> String.replace(o, "\n", "|"))')"
    case "$out" in *"$parent/smoke-build/obj"*"smoke-tool-ok"*) pass "agent session sees the variable and the path dir" ;; *) fail "agent session does not: $out" ;; esac
  else
    skip "agent session check (set SMOKE_AGENT=1)"
  fi

  # --- 1, 5 and 20 entries --------------------------------------------------------
  for n in 1 5 20; do
    t_n="$(make_target "vol-n$n")"
    toml=""
    i=1
    while [ "$i" -le "$n" ]; do
      toml="$toml[[volume]]
name = \"v$i\"
path = \"$parent/v$i\"
"
      i=$((i + 1))
    done
    vol_write "$t_n" "$toml"
    vol_eval "$t_n" 'IO.puts("up")' >/dev/null
    [ "$(vol_count "$(vol_segment "$t_n")")" = "$n" ] && pass "$n declared volume(s) created" || fail "expected $n volumes"
    purge_target "$t_n"
  done

  # --- isolation: same volume name, two targets (FR-011) --------------------------
  t2="$(make_target vol-b)"
  vol_write "$t2" "[[volume]]
name = \"smoke-build\"
path = \"$parent/smoke-build\"
env = { BUILD_DIR = \"$parent/smoke-build\" }"
  out="$(vol_eval "$t2" 'IO.puts("VOL_B_HAS=#{File.exists?("/var/lib/autonomous/volumes/smoke-build/obj/marker")}")')"
  case "$out" in *"VOL_B_HAS=false"*) pass "same-named volume of another target is separate" ;; *) fail "volumes leaked across targets: $out" ;; esac

  # --- rejected declarations never half-start an instance (SC-003) ----------------
  t3="$(make_target vol-bad)"
  seg3="$(vol_segment "$t3")"
  vol_reject() { # vol_reject <label> <toml>
    vol_write "$t3" "$2"
    rc=0
    scripts/autonomous shell --target "$t3" </dev/null >/dev/null 2>&1 || rc=$?
    if [ "$rc" = 2 ] && [ "$(vol_count "$seg3")" = 0 ] \
      && [ -z "$(docker ps -aq --filter "label=com.docker.compose.project=autonomous-$seg3")" ]; then
      pass "rejected ($1): exit 2, no container, no volume"
    else
      fail "rejection ($1) exit=$rc volumes=$(vol_count "$seg3")"
    fi
  }
  vol_reject "name" "[[volume]]
name = \"Bad Name\"
path = \"$parent/x\""
  vol_reject "path" "[[volume]]
name = \"x\"
path = \"/workspace/x\""
  vol_reject "variable" "[[volume]]
name = \"x\"
path = \"$parent/x\"
env = { PATH = \"/x\" }"
  vol_reject "path dir" "[[volume]]
name = \"x\"
path = \"$parent/x\"
path_dirs = [\"/usr/bin\"]"
  vol_reject "malformed" "[[volume]
name ="
  purge_target "$t3"

  # --- retired host declaration is refused; --init is retired (058 US3) ------------
  t5="$(make_target vol-host)"
  seg5="$(vol_segment "$t5")"
  mkdir -p "$(dirname "$(vol_host_file "$t5")")"
  : >"$(vol_host_file "$t5")"
  rc=0
  out="$(scripts/autonomous shell --target "$t5" </dev/null 2>&1)" || rc=$?
  if [ "$rc" = 2 ] && [ "$(vol_count "$seg5")" = 0 ] \
    && [ -z "$(docker ps -aq --filter "label=com.docker.compose.project=autonomous-$seg5")" ]; then
    pass "host volumes.toml refused: exit 2, no container, no volume"
  else
    fail "host volumes.toml exit=$rc: $out"
  fi
  rc=0
  out="$(scripts/autonomous volumes --target "$t5" --init 2>&1)" || rc=$?
  case "$rc:$out" in
    2:*"volumes --init is retired"*) pass "volumes --init refused by name (exit 2)" ;;
    *) fail "volumes --init exit=$rc: $out" ;;
  esac
  purge_target "$t5"

  # --- reset-cache and purge (US3, FR-016..FR-018) ---------------------------------
  t4="$(make_target vol-reset)"
  seg4="$(vol_segment "$t4")"
  vol_write "$t4" "[[volume]]
name = \"keep\"
path = \"$parent/keep\"
env = { KEEP_DIR = \"$parent/keep\" }

[[volume]]
name = \"wipe\"
path = \"$parent/wipe\"
env = { WIPE_DIR = \"$parent/wipe\" }"
  vol_eval "$t4" 'File.write!(System.fetch_env!("KEEP_DIR") <> "/m", "1"); File.write!(System.fetch_env!("WIPE_DIR") <> "/m", "1")' >/dev/null
  out="$(scripts/autonomous reset-cache --target "$t4" --volume wipe 2>&1)"
  case "$out" in *"wipe removed"*) pass "reset-cache removed the named volume" ;; *) fail "reset by name: $out" ;; esac
  out="$(vol_eval "$t4" 'IO.puts("KEEP=#{File.exists?(System.fetch_env!("KEEP_DIR") <> "/m")} WIPE=#{File.exists?(System.fetch_env!("WIPE_DIR") <> "/m")}")')"
  case "$out" in *"KEEP=true WIPE=false"*) pass "only the named volume was emptied" ;; *) fail "reset scope: $out" ;; esac
  out="$(scripts/autonomous reset-cache --target "$t4" --volume wipe 2>&1)"
  scripts/autonomous reset-cache --target "$t4" --volume wipe >/dev/null 2>&1 \
    && pass "reset-cache is idempotent" || fail "second reset failed: $out"
  out="$(scripts/autonomous reset-cache --target "$t4" --volume nope 2>&1)" && rc=0 || rc=$?
  [ "$rc" = 2 ] && pass "unknown volume refused" || fail "unknown volume exit=$rc: $out"
  scripts/autonomous console --target "$t4" >/dev/null 2>&1 || true
  out="$(scripts/autonomous reset-cache --target "$t4" 2>&1)" && rc=0 || rc=$?
  [ "$rc" = 75 ] && pass "reset-cache refused while the instance is up" || fail "running reset exit=$rc: $out"
  scripts/autonomous stop --target "$t4" >/dev/null 2>&1
  out="$(scripts/autonomous reset-cache --target "$t4" 2>&1)"
  case "$out" in *"keep removed"*) pass "reset-cache with no names removes every declared volume" ;; *) fail "reset all: $out" ;; esac
  vol_eval "$t4" 'IO.puts("up")' >/dev/null
  scripts/autonomous stop --target "$t4" --purge >/dev/null 2>&1
  [ "$(vol_count "$seg4")" = 0 ] && pass "stop --purge removed the segment's user volumes" || fail "volumes remain after purge"
  purge_target "$t4"

  purge_target "$t"
  purge_target "$t2"
  [ "$(vol_count "$seg")" = 0 ] && pass "stop --purge removed the declared volumes" || fail "volumes remain after purge"
}

# Feature 046: container engine sidecar. Hand-run against real images (needs
# a target file with `docker = true` (the start builds the engine image), Compose >= 2.24.4, a host that permits
# privileged containers). SMOKE_IMAGE=autonomous-release:local runs it against the
# release image. Steps follow specs/046-docker-sidecar/quickstart.md section 2.
engine() {
  echo "== Container engine sidecar (feature 046) =="

  service=console
  case "$IMAGE" in
    *release*)
      service=release
      AUTONOMOUS_SECRET_KEY_BASE="${AUTONOMOUS_SECRET_KEY_BASE:-$(python3 -c 'import secrets; print(secrets.token_hex(32))')}"
      export AUTONOMOUS_SECRET_KEY_BASE ;;
  esac

  t="$(make_target engine-smoke)"
  declare_caps "$t" 'docker = true'
  # The wrapper mounts the symlink-resolved path (/var -> /private/var on macOS); use the same.
  t="$(cd "$t" && pwd -P)"
  seg="$(basename "$(instance_dir_of "$t")")"
  proj="autonomous-$seg"
  port="$(free_port)"

  # Step 2: an instance whose file declares docker = true reaches a ready engine through DOCKER_HOST.
  started="$(date +%s)"
  out="$(scripts/autonomous "$service" --target "$t" --port "$port" 2>&1)" && rc=0 || rc=$?
  if [ "$rc" != 0 ]; then
    fail "step 2: start with docker = true (exit $rc): $(printf '%s' "$out" | tail -n 3)"
    engine_teardown "$t" "$proj"
    return
  fi
  agent="$(docker ps -q --filter "label=com.docker.compose.project=$proj" --filter "label=com.docker.compose.service=$service" | head -n1)"
  eng() { docker exec -i "$agent" sh -c "$1"; }

  # Step 1: the target image carries the client and both plugins (the base image does not).
  check "step 1: docker, docker compose and docker buildx run in the target image" \
    eng 'docker --version && docker compose version && docker buildx version'
  ver="$(eng 'docker version --format "{{.Server.Version}}"' 2>/dev/null)"
  if [ -n "$ver" ]; then
    pass "step 2: engine $ver reachable through DOCKER_HOST ($(( $(date +%s) - started ))s from start to console)"
  else
    fail "step 2: no server version from the engine"
  fi

  # Step 3: a bind mount of the target resolves to the same files, and what a
  # container writes there is owned by the operator.
  eng "echo hello > '$t/smoke-f' && docker pull -q alpine:3 >/dev/null" >/dev/null 2>&1
  got="$(eng "docker run --rm -v '$t:$t' alpine:3 sh -c 'cat $t/smoke-f; echo x > $t/smoke-g'" 2>/dev/null)"
  if [ "$got" = hello ] && [ "$(eng "stat -c %u '$t/smoke-g'" 2>/dev/null)" = "$(id -u)" ]; then
    pass "step 3: worktree mount round-trip; the written file is owned by uid $(id -u)"
  else
    fail "step 3: mount round-trip (read '$got')"
  fi

  # Step 4: a published port answers on localhost, in the agent's own namespace.
  eng 'docker run -d --name smoke-web -p 18080:80 nginx:alpine' >/dev/null 2>&1
  i=0
  until eng 'curl -sf http://localhost:18080/' >/dev/null 2>&1 || [ "$i" -ge 20 ]; do i=$((i + 1)); sleep 1; done
  check "step 4: published port reachable on localhost" eng 'curl -sf http://localhost:18080/'
  eng 'docker rm -f -v smoke-web' >/dev/null 2>&1

  # Step 5: a two-service compose stack: name resolution, a relative bind mount, a
  # published port and a build: service; up --wait, probe, down; nothing left.
  eng "mkdir -p '$t/stack/data' '$t/stack/b' && echo data > '$t/stack/data/f' \
    && printf 'FROM alpine:3\nRUN echo built > /built\n' > '$t/stack/b/Dockerfile' \
    && cat > '$t/stack/compose.yaml' <<'YAML'
services:
  db:
    image: nginx:alpine
    ports: ['18081:80']
    volumes: ['./data:/usr/share/nginx/html/data:ro']
  built:
    build: ./b
    command: ['sleep', '600']
  probe:
    image: alpine:3
    depends_on: { db: { condition: service_started } }
    command: ['sh', '-c', 'sleep 1; wget -qO- http://db/data/f']
YAML" >/dev/null 2>&1
  if eng "cd '$t/stack' && docker compose up -d --wait db built" >/dev/null 2>&1 \
    && [ "$(eng "cd '$t/stack' && docker compose run --rm probe" 2>/dev/null | tr -d '\r')" = data ] \
    && eng 'curl -sf http://localhost:18081/data/f' >/dev/null 2>&1; then
    pass "step 5: two-service stack (name resolution, relative mount, published port, build:)"
  else
    fail "step 5: compose stack"
  fi
  eng "cd '$t/stack' && docker compose down -v --remove-orphans" >/dev/null 2>&1
  left="$(eng 'docker ps -aq; docker network ls -q --filter type=custom' 2>/dev/null | tr -d '[:space:]')"
  [ -z "$left" ] && pass "step 5: nothing left after the stack came down" || fail "step 5: residue after down: $left"

  # Step 6: the session sees only the sidecar's engine, never the host's containers.
  host_ids="$(docker ps -aq | sort)"
  sess_ids="$(eng 'docker ps -aq' 2>/dev/null | tr -d '\r' | sort)"
  if [ -z "$sess_ids" ] || [ -z "$(comm -12 <(printf '%s\n' "$host_ids") <(printf '%s\n' "$sess_ids"))" ]; then
    pass "step 6: docker ps -a from the session lists none of the host's containers"
  else
    fail "step 6: the session sees host containers"
  fi

  # Step 7: the agent container is exactly as unprivileged as without the sidecar.
  priv="$(docker inspect -f '{{.HostConfig.Privileged}}|{{len .HostConfig.CapAdd}}|{{len .HostConfig.Devices}}' "$agent")"
  [ "$priv" = "false|0|0" ] && pass "step 7: agent Privileged=false, no CapAdd, no Devices" || fail "step 7: agent privilege is $priv"

  # Step 8: even --privileged and a host-root bind land in the sidecar, not on the host.
  eng 'docker pull -q alpine:3' >/dev/null 2>&1
  root_ls="$(eng 'docker run --rm -v /:/host alpine:3 ls /host/home' 2>/dev/null | tr -d '\r')"
  # The sidecar bind-mounts the state root (~/.autonomous) at its host path, which creates the
  # host user's home directory inside the sidecar. That directory must hold nothing else.
  home_name="$(basename "$HOME")"
  home_ls="$(eng "docker run --rm -v /:/host alpine:3 ls -A /host/home/$home_name" 2>/dev/null | tr -d '\r')"
  if printf '%s\n' "$root_ls" | grep -qx rootless && [ "$home_ls" = .autonomous ] || {
    printf '%s\n' "$root_ls" | grep -qx rootless && ! printf '%s\n' "$root_ls" | grep -qx "$home_name"
  }; then
    pass "step 8: -v /:/host shows the sidecar filesystem, not the host's"
  else
    fail "step 8: -v /:/host listing: $root_ls; /home/$home_name: $home_ls"
  fi
  disk="$(eng 'docker run --rm --privileged alpine:3 sh -c "mkdir -p /m && mount /dev/sda1 /m 2>&1 || mount /dev/vda1 /m 2>&1" ' 2>&1 || true)"
  case "$disk" in
    *"Operation not permitted"* | *"Permission denied"* | *"No such file"*) pass "step 8: a --privileged container cannot mount a host disk" ;;
    "") fail "step 8: a --privileged container mounted a host disk" ;;
    *) pass "step 8: a --privileged container cannot mount a host disk ($(printf '%s' "$disk" | head -n1))" ;;
  esac
  published="$(docker port "$(docker ps -q --filter "label=com.docker.compose.project=$proj" --filter "label=com.docker.compose.service=engine" | head -n1)")"
  if printf '%s\n' "$published" | grep -q '4000/tcp' && ! printf '%s\n' "$published" | grep -q 2375; then
    pass "step 8: host publishes only the console port (2375 absent)"
  else
    fail "step 8: published ports: $published"
  fi

  # Step 9: the phase-boundary sweep (the same commands ContainerEngine.cleanup runs)
  # removes containers, networks and volumes but keeps images.
  eng "docker network create smoke-net && docker volume create smoke-vol \
    && docker run -d --name smoke-keep --network smoke-net -v smoke-vol:/d alpine:3 sleep 600" >/dev/null 2>&1
  eng 'ids="$(docker ps -aq)"; [ -z "$ids" ] || docker rm -f -v $ids; docker network prune -f; docker volume prune -af' >/dev/null 2>&1
  left="$(eng 'docker ps -aq; docker network ls -q --filter type=custom; docker volume ls -q' 2>/dev/null | tr -d '[:space:]')"
  images="$(eng 'docker images -q alpine:3' 2>/dev/null | tr -d '[:space:]')"
  if [ -z "$left" ] && [ -n "$images" ]; then
    pass "step 9: sweep left no containers/networks/volumes and kept the image"
  else
    fail "step 9: sweep residue '$left', image '$images'"
  fi

  # Step 10: images survive stop -> start (no download).
  scripts/autonomous stop --target "$t" >/dev/null 2>&1
  out="$(scripts/autonomous "$service" --target "$t" --port "$(free_port)" 2>&1)" && rc=0 || rc=$?
  agent="$(docker ps -q --filter "label=com.docker.compose.project=$proj" --filter "label=com.docker.compose.service=$service" | head -n1)"
  if [ "$rc" = 0 ] && [ -n "$(eng 'docker images -q alpine:3' 2>/dev/null | tr -d '[:space:]')" ]; then
    pass "step 10: the pulled image survived stop and start"
  else
    fail "step 10: image gone after restart (exit $rc)"
  fi

  # Step 11: stop --purge empties the engine; a second target is isolated from the first.
  t2="$(make_target engine-smoke2)"
  declare_caps "$t2" 'docker = true'
  t2="$(cd "$t2" && pwd -P)"
  scripts/autonomous stop --target "$t" --purge >/dev/null 2>&1
  out="$(scripts/autonomous "$service" --target "$t" --port "$(free_port)" 2>&1)" && rc=0 || rc=$?
  agent="$(docker ps -q --filter "label=com.docker.compose.project=$proj" --filter "label=com.docker.compose.service=$service" | head -n1)"
  if [ "$rc" = 0 ] && [ -z "$(eng 'docker images -q' 2>/dev/null | tr -d '[:space:]')" ]; then
    pass "step 11: after stop --purge the engine starts empty"
  else
    fail "step 11: engine not empty after purge (exit $rc)"
  fi
  eng 'docker pull -q alpine:3' >/dev/null 2>&1
  seg2="$(basename "$(instance_dir_of "$t2")")"
  proj2="autonomous-$seg2"
  if scripts/autonomous "$service" --target "$t2" --port "$(free_port)" >/dev/null 2>&1; then
    agent2="$(docker ps -q --filter "label=com.docker.compose.project=$proj2" --filter "label=com.docker.compose.service=$service" | head -n1)"
    if [ -z "$(docker exec "$agent2" docker images -q 2>/dev/null | tr -d '[:space:]')" ]; then
      pass "step 11: a second target's engine does not see the first target's images"
    else
      fail "step 11: engine storage is shared between targets"
    fi
  else
    fail "step 11: second target did not start with docker = true"
  fi
  engine_teardown "$t2" "$proj2"

  # Step 12: reset-cache --engine on a stopped instance removes only the storage volume.
  scripts/autonomous stop --target "$t" >/dev/null 2>&1
  seg_label="${proj#autonomous-}"
  before="$(docker volume ls -q --filter "label=dev.autonomous.segment=$seg_label" | wc -l | tr -d ' ')"
  out="$(scripts/autonomous reset-cache --target "$t" --engine 2>&1)" && rc=0 || rc=$?
  after="$(docker volume ls -q --filter "label=dev.autonomous.segment=$seg_label" | wc -l | tr -d ' ')"
  eng_left="$(docker volume ls -q --filter "label=dev.autonomous.kind=engine-storage" --filter "label=dev.autonomous.segment=$seg_label")"
  if [ "$rc" = 0 ] && [ -z "$eng_left" ] && [ "$after" = "$((before - 1))" ]; then
    pass "step 12: reset-cache --engine removed only the engine storage ($out)"
  else
    fail "step 12: reset-cache --engine (exit $rc, volumes $before -> $after): $out"
  fi

  # Step 13: the probe the Configuration row runs (`docker version --format
  # '{{.Server.Version}}'`) answers while the engine is up and fails once it is stopped.
  # (The rendered row is a LiveView check: see quickstart.md section 2, step 13.)
  out="$(scripts/autonomous "$service" --target "$t" --port "$(free_port)" 2>&1)" && rc=0 || rc=$?
  agent="$(docker ps -q --filter "label=com.docker.compose.project=$proj" --filter "label=com.docker.compose.service=$service" | head -n1)"
  probe='docker version --format "{{.Server.Version}}"'
  if [ "$rc" = 0 ] && [ -n "$(eng "$probe" 2>/dev/null | tr -d '[:space:]')" ]; then
    engine_cid="$(docker ps -q --filter "label=com.docker.compose.project=$proj" --filter "label=com.docker.compose.service=engine" | head -n1)"
    docker stop "$engine_cid" >/dev/null 2>&1
    if eng "timeout 8 $probe" >/dev/null 2>&1; then
      fail "step 13: the probe still answers after the engine was stopped"
    else
      pass "step 13: probe answers with the engine up and fails once it is stopped"
    fi
  else
    fail "step 13: no probe answer from a freshly started docker = true instance (exit $rc)"
  fi
  engine_teardown "$t" "$proj"

  # Step 14: an instance whose file has no docker capability has no engine container and no DOCKER_HOST.
  t3="$(make_target engine-smoke3)"
  t3="$(cd "$t3" && pwd -P)"
  seg3="$(basename "$(instance_dir_of "$t3")")"
  proj3="autonomous-$seg3"
  if scripts/autonomous "$service" --target "$t3" --port "$(free_port)" >/dev/null 2>&1; then
    agent3="$(docker ps -q --filter "label=com.docker.compose.project=$proj3" --filter "label=com.docker.compose.service=$service" | head -n1)"
    n_engine="$(docker ps -aq --filter "label=com.docker.compose.project=$proj3" --filter "label=com.docker.compose.service=engine" | wc -l | tr -d ' ')"
    dh="$(docker exec "$agent3" sh -c 'printf %s "${DOCKER_HOST:-}${AUTONOMOUS_CONTAINER_ENGINE_REQUESTED:-}"' 2>/dev/null)"
    if [ "$n_engine" = 0 ] && [ -z "$dh" ]; then
      pass "step 14: an instance without docker = true has no engine container and no DOCKER_HOST"
    else
      fail "step 14: engine containers=$n_engine, engine env='$dh'"
    fi
  else
    fail "step 14: instance without docker = true did not start"
  fi
  purge_target "$t3"
}

# Remove an engine smoke instance: the wrapper's own stop --purge, then a label-based
# sweep so a half-started instance never leaks a sidecar or its storage volume.
engine_teardown() { # engine_teardown <target> <project>
  purge_target "$1"
  ids="$(docker ps -aq --filter "label=com.docker.compose.project=$2")"
  # shellcheck disable=SC2086
  [ -z "$ids" ] || docker rm -f -v $ids >/dev/null 2>&1
  for v in $(docker volume ls -q --filter "label=dev.autonomous.kind=engine-storage" \
    --filter "label=dev.autonomous.segment=${2#autonomous-}"); do docker volume rm "$v" >/dev/null 2>&1; done
}

# Feature 050: a published release with docker = true under a host identity other than 1000:1000.
# Needs a published reference (argument or SMOKE_PUBLISHED) and `docker login ghcr.io`; not in `all`.
# Optional: SMOKE_PUSH_REMOTE=<ssh url of a scratch repo> with a host SSH agent (and a host `gh`
# login) also checks fetch, push and `gh auth status` from inside the instance.
published_identity() {
  echo "== Published runtime identity (feature 050) =="
  uid="$(id -u)"
  gid="$(id -g)"
  if [ "$uid" = 0 ] || [ "$gid" = 0 ] || { [ "$uid" = 1000 ] && [ "$gid" = 1000 ]; }; then
    skip "host identity is $uid:$gid; run as a non-root user other than 1000:1000 (for example 1003:1003)"
    return
  fi
  if [ -z "$published_ref" ]; then
    skip "no published reference (pass <ref> or set SMOKE_PUBLISHED, e.g. edge)"
    return
  fi
  registry="${AUTONOMOUS_REGISTRY:-ghcr.io/rzcastilho}"
  engine_ref="$registry/autonomous-engine:$published_ref"

  AUTONOMOUS_SECRET_KEY_BASE="${AUTONOMOUS_SECRET_KEY_BASE:-$(python3 -c 'import secrets; print(secrets.token_hex(32))')}"
  export AUTONOMOUS_SECRET_KEY_BASE
  XDG_CONFIG_HOME="$(mktemp -d)"
  export XDG_CONFIG_HOME
  printf '%s\n' "$XDG_CONFIG_HOME" >>"$smoke_list"

  t="$(make_target published-identity)"
  t="$(cd "$t" && pwd -P)"
  seg="$(basename "$(instance_dir_of "$t")")"
  proj="autonomous-$seg"
  port="$(free_port)"

  # A declared volume (FR-006, US2 scenario 4): its mount root must be operator-owned and writable.
  parent=/var/lib/autonomous/volumes
  printf 'version = 1\n\n[image.capabilities]\ndocker = true\n\n[[volume]]\nname = "smoke-id"\npath = "%s/smoke-id"\n' "$parent" \
    >"$t/.autonomous.toml"

  login=""
  [ -f "$HOME/.claude.json" ] && login="--with-login"

  # Step 1: starts with no exit 80 and no local image; the console answers.
  # shellcheck disable=SC2086
  out="$(scripts/autonomous release --target "$t" --port "$port" --published "$published_ref" $login 2>&1)" && rc=0 || rc=$?
  if [ "$rc" != 0 ]; then
    fail "step 1: published docker = true start as $uid:$gid (exit $rc): $(printf '%s' "$out" | tail -n 3)"
    engine_teardown "$t" "$proj"
    return
  fi
  pass "step 1: published release with docker = true started as $uid:$gid (no exit 80)"
  if http_ok "$port"; then pass "step 1: console answers on 127.0.0.1:$port"; else fail "step 1: console did not answer"; fi

  agent="$(docker ps -q --filter "label=com.docker.compose.project=$proj" --filter "label=com.docker.compose.service=release" | head -n1)"
  engine_cid="$(docker ps -q --filter "label=com.docker.compose.project=$proj" --filter "label=com.docker.compose.service=engine" | head -n1)"
  ag() { docker exec -i "$agent" sh -c "$1"; }

  # Step 2: the daemon (and rootlesskit) run as the operator; only the container's init is root.
  dprocs="$(docker top "$engine_cid" -eo pid,uid,args 2>/dev/null | awk '$3 ~ /^(dockerd|rootlesskit)/ { print $2 }')"
  if [ -n "$dprocs" ] && ! printf '%s\n' "$dprocs" | grep -qvx "$uid"; then
    pass "step 2: dockerd and rootlesskit run as uid $uid"
  else
    fail "step 2: dockerd/rootlesskit uids: ${dprocs:-none} (expected only $uid)"
  fi

  # Step 3: a session container's file in the target is owned by the operator.
  ag "docker pull -q alpine:3 >/dev/null 2>&1; docker run --rm -v '$t:$t' alpine:3 touch '$t/smoke-x'" >/dev/null 2>&1
  if [ "$(stat -c %u "$t/smoke-x" 2>/dev/null)" = "$uid" ]; then
    pass "step 3: file written through the engine is owned by uid $uid"
  else
    fail "step 3: smoke-x owner is '$(stat -c %u "$t/smoke-x" 2>/dev/null)', expected $uid"
  fi

  # Step 4: the agent container resolves the account and writes its home. `docker exec` does
  # not inherit the entrypoint's exports, so pass the generated nss_wrapper files explicitly.
  agx() {
    docker exec -i -e LD_PRELOAD=libnss_wrapper.so -e NSS_WRAPPER_PASSWD=/tmp/autonomous-nss/passwd \
      -e NSS_WRAPPER_GROUP=/tmp/autonomous-nss/group -e HOME=/home/autonomous -e USER=autonomous \
      "$agent" sh -c "$1"
  }
  if [ "$(agx 'id -un' 2>/dev/null | tr -d '\r')" = autonomous ] && agx 'test -w "$HOME"' >/dev/null 2>&1; then
    pass "step 4: id -un is autonomous and HOME is writable"
  else
    fail "step 4: account or home not usable in the agent container"
  fi

  # Step 5: the declared volume's mount root is operator-owned and writable.
  if [ "$(ag "stat -c %u '$parent/smoke-id'" 2>/dev/null | tr -d '\r')" = "$uid" ] \
    && ag "touch '$parent/smoke-id/probe'" >/dev/null 2>&1; then
    pass "step 5: declared volume root is owned by uid $uid and writable"
  else
    fail "step 5: declared volume root not operator-owned/writable"
  fi

  # Step 6: publishing credentials (needs a host SSH agent and a scratch remote).
  if [ -n "${SMOKE_PUSH_REMOTE:-}" ] && [ -n "${SSH_AUTH_SOCK:-}" ] && [ -S "$SSH_AUTH_SOCK" ]; then
    br="smoke-050-$$"
    if ag "cd '$t' && git fetch '$SMOKE_PUSH_REMOTE' >/dev/null 2>&1 \
      && git -c user.name=smoke -c user.email=smoke@example.invalid commit -q --allow-empty -m smoke \
      && git push '$SMOKE_PUSH_REMOTE' HEAD:refs/heads/$br >/dev/null 2>&1 \
      && git push '$SMOKE_PUSH_REMOTE' --delete $br >/dev/null 2>&1"; then
      pass "step 6: git fetch and push of a scratch branch succeed inside the instance"
    else
      fail "step 6: git fetch/push failed inside the instance"
    fi
    if ag 'gh auth status' >/dev/null 2>&1; then
      pass "step 6: gh auth status succeeds inside the instance"
    else
      skip "step 6: gh auth status failed (no host gh login or GH_TOKEN?)"
    fi
  else
    skip "step 6: set SMOKE_PUSH_REMOTE and run with a host SSH agent to check fetch/push/gh"
  fi
  engine_teardown "$t" "$proj"

  # Step 7: the prelude refuses root and non-numeric identities before changing anything.
  for pair in "0 $gid" "$uid 0" "abc $gid"; do
    set -- $pair
    pout="$(docker run --rm --user 0:0 --network none --entrypoint /usr/local/bin/engine-identity.sh \
      -e "AUTONOMOUS_ENGINE_UID=$1" -e "AUTONOMOUS_ENGINE_GID=$2" "$engine_ref" 2>&1)" && prc=0 || prc=$?
    case "$pout" in
      *"engine identity $1:$2 refused: "*) [ "$prc" = 1 ] && pass "step 7: prelude refuses $1:$2" || fail "step 7: $1:$2 refused with exit $prc" ;;
      *) fail "step 7: prelude did not refuse $1:$2 (exit $prc): $pout" ;;
    esac
  done
}

# Feature 053: the target image build against a real engine (quickstart rows 1-2, 4-7, 9-10).
# Needs the release image (scripts/autonomous build --release) and network access for the
# fixture's `apt` and `mise` downloads. Not part of `all`. Rows 3, 8, 11 and 12 (session launch
# env, a published image under another UID, two simultaneous starts, a shadowed python3) stay
# by hand: see specs/053-target-image-build/quickstart.md.
target_image() {
  echo "== Target image build (feature 053) =="
  AUTONOMOUS_SECRET_KEY_BASE="${AUTONOMOUS_SECRET_KEY_BASE:-$(python3 -c 'import secrets; print(secrets.token_hex(32))')}"
  export AUTONOMOUS_SECRET_KEY_BASE
  XDG_CONFIG_HOME="$(mktemp -d)"
  export XDG_CONFIG_HOME
  printf '%s\n' "$XDG_CONFIG_HOME" >>"$smoke_list"

  t="$(make_target target-image)"
  t="$(cd "$t" && pwd -P)"
  seg="$(basename "$(instance_dir_of "$t")")"
  proj="autonomous-$seg"
  repo_name="autonomous-target-$seg"
  commit_target() {
    git -C "$t" add -A
    git -C "$t" -c user.name=smoke -c user.email=smoke@example.com commit -q -m "$1"
  }
  write_toml() { # write_toml <extra [image] lines>
    printf 'version = 1\n\n[image]\napt = ["jq"]\n%s\n' "$1" >"$t/.autonomous.toml"
    cat >>"$t/.autonomous.toml" <<'TOML'

[[image.manager]]
name = "mise"
install = ["curl -fsSL https://mise.run | MISE_INSTALL_PATH=/usr/local/bin/mise sh"]
files = ["mise.toml"]
run = [
  "mkdir -p /etc/mise && printf '[settings]\\ntrusted_config_paths = [\"/\"]\\n' > /etc/mise/config.toml",
  "MISE_DATA_DIR=/opt/toolchain/mise mise install",
]
path = ["/opt/toolchain/mise/shims"]
env = { MISE_GLOBAL_CONFIG_FILE = "/opt/autonomous/target/mise.toml", MISE_DATA_DIR = "/opt/toolchain/mise" }
TOML
  }
  printf '[tools]\nnode = "20.18.1"\n' >"$t/mise.toml"
  write_toml 'setup = ["jq --version"]'
  commit_target "target image fixture"
  port="$(free_port)"

  # Row 1: first start builds, prints steps, console comes up.
  out="$(scripts/autonomous release --target "$t" --port "$port" 2>&1)" && rc=0 || rc=$?
  if [ "$rc" = 0 ] && printf '%s' "$out" | grep -q 'building (first image of this segment)' \
    && printf '%s' "$out" | grep -q 'autonomous: step ' && printf '%s' "$out" | grep -q ' built$'; then
    pass "row 1: first start built the target image with step lines"
  else
    fail "row 1: start (exit $rc): $(printf '%s' "$out" | tail -n 4)"
    engine_teardown "$t" "$proj"
    return
  fi

  # Row 2: a tool from mise.toml runs with no install.
  agent="$(docker ps -q --filter "label=com.docker.compose.project=$proj" --filter "label=com.docker.compose.service=release" | head -n1)"
  if [ "$(docker exec "$agent" sh -c 'PATH="/opt/toolchain/mise/shims:$PATH" node --version' 2>/dev/null | tr -d '\r')" = v20.18.1 ]; then
    pass "row 2: node v20.18.1 runs from the image"
  else
    fail "row 2: node --version did not print v20.18.1"
  fi

  # Row 4: restart reuses.
  scripts/autonomous stop --target "$t" >/dev/null 2>&1
  out="$(scripts/autonomous release --target "$t" --port "$(free_port)" 2>&1)" && rc=0 || rc=$?
  if [ "$rc" = 0 ] && printf '%s' "$out" | grep -q ' reused$' && ! printf '%s' "$out" | grep -q 'autonomous: step '; then
    pass "row 4: second start reused the image"
  else
    fail "row 4: second start (exit $rc): $(printf '%s' "$out" | tail -n 3)"
  fi
  scripts/autonomous stop --target "$t" >/dev/null 2>&1

  # Row 5: comment and key order change nothing.
  { printf '# a comment\n'; cat "$t/.autonomous.toml"; } >"$t/.autonomous.toml.new" && mv "$t/.autonomous.toml.new" "$t/.autonomous.toml"
  commit_target "comment only"
  out="$(scripts/autonomous release --target "$t" --port "$(free_port)" 2>&1)" && rc=0 || rc=$?
  if [ "$rc" = 0 ] && printf '%s' "$out" | grep -q ' reused$'; then
    pass "row 5: a comment edit keeps the tag"
  else
    fail "row 5: comment edit rebuilt (exit $rc)"
  fi
  scripts/autonomous stop --target "$t" >/dev/null 2>&1

  # Row 6: a real change builds, names the change, and leaves one image.
  printf '[tools]\nnode = "20.18.0"\n' >"$t/mise.toml"
  commit_target "node 20.18.0"
  out="$(scripts/autonomous release --target "$t" --port "$(free_port)" 2>&1)" && rc=0 || rc=$?
  n_images="$(docker image ls -q --filter "label=dev.autonomous.kind=target-image" --filter "label=dev.autonomous.segment=$seg" | sort -u | wc -l | tr -d ' ')"
  if [ "$rc" = 0 ] && printf '%s' "$out" | grep -q 'changed: manager files' && [ "$n_images" = 1 ]; then
    pass "row 6: version change rebuilt, named manager files, one image left"
  else
    fail "row 6: exit $rc, images=$n_images: $(printf '%s' "$out" | grep 'autonomous: image' | tail -n 3)"
  fi
  scripts/autonomous stop --target "$t" >/dev/null 2>&1

  # Row 7: a failing setup command exits 84, names the step and starts nothing.
  write_toml 'setup = ["false"]'
  commit_target "failing setup"
  before="$(docker ps -aq | wc -l | tr -d ' ')|$(docker network ls -q | wc -l | tr -d ' ')|$(docker volume ls -q | wc -l | tr -d ' ')"
  out="$(scripts/autonomous release --target "$t" --port "$(free_port)" 2>&1)" && rc=0 || rc=$?
  after="$(docker ps -aq | wc -l | tr -d ' ')|$(docker network ls -q | wc -l | tr -d ' ')|$(docker volume ls -q | wc -l | tr -d ' ')"
  if [ "$rc" = 84 ] && printf '%s' "$out" | grep -q 'failed at step: setup: false' \
    && printf '%s' "$out" | grep -q 'full build log:' && [ "$before" = "$after" ]; then
    pass "row 7: failed setup exited 84, named the step, created nothing"
  else
    fail "row 7: exit $rc, before=$before after=$after"
  fi

  # Row 9: build commands see no host path and no publishing credential.
  write_toml 'setup = ["ls / /home; env"]'
  commit_target "isolation probe"
  scripts/autonomous release --target "$t" --port "$(free_port)" >/dev/null 2>&1
  log="$(find "$HOME" "${XDG_STATE_HOME:-/nonexistent}" -path "*target-images/$seg/build.log" 2>/dev/null | head -n1)"
  if [ -n "$log" ] && ! grep -qE "$t|SSH_AUTH_SOCK|GH_TOKEN|GITHUB_TOKEN|GH_CONFIG_DIR" "$log"; then
    pass "row 9: build log holds no target path and no publishing variable"
  else
    fail "row 9: build log missing or leaks host data (${log:-no log})"
  fi
  scripts/autonomous stop --target "$t" >/dev/null 2>&1

  # Feature 054: declared environment reaches the VM boot capture, never a session; fixed per start.
  write_toml 'setup = ["true"]'
  sed -i 's|^env = {.*|env = { MISE_DATA_DIR = "/opt/toolchain/mise", PROBE_HOME = "$HOME/literal" }|' "$t/.autonomous.toml"
  commit_target "declared environment probe"
  if scripts/autonomous release --target "$t" --port "$(free_port)" >/dev/null 2>&1; then
    os_env="$(rpc_val 'System.get_env("AUTONOMOUS_DECLARED_ENV")')"
    captured="$(rpc_val 'Application.get_env(:autonomous, :declared_environment) |> is_binary()')"
    if [ "$os_env" = nil ] && [ "$captured" = true ]; then
      pass "054: VM boot captured the declared environment and removed it from the OS env"
    else
      fail "054: os_env=$os_env captured=$captured"
    fi
    literal="$(rpc_val 'Application.get_env(:autonomous, :declared_environment)')"
    if printf '%s' "$literal" | grep -qF '$HOME/literal'; then
      pass "054: manager env value with \$HOME arrived literally"
    else
      fail "054: \$HOME was interpolated or the value is missing"
    fi
    before_tag="$(rpc_val 'Autonomous.DeclaredEnvironment.current() |> elem(1) |> Map.get(:tag)')"
    sed -i 's|^apt = .*|apt = ["jq", "tree"]|' "$t/.autonomous.toml"
    after_tag="$(rpc_val 'Autonomous.DeclaredEnvironment.current() |> elem(1) |> Map.get(:tag)')"
    if [ -n "$before_tag" ] && [ "$before_tag" = "$after_tag" ]; then
      pass "054: editing .autonomous.toml after start leaves the declared environment unchanged"
    else
      fail "054: declared environment changed without a restart ($before_tag vs $after_tag)"
    fi
    scripts/autonomous stop --target "$t" >/dev/null 2>&1
    commit_target "declared environment apt change"
    scripts/autonomous release --target "$t" --port "$(free_port)" >/dev/null 2>&1
    new_tag="$(rpc_val 'Autonomous.DeclaredEnvironment.current() |> elem(1) |> Map.get(:tag)')"
    if [ -n "$new_tag" ] && [ "$new_tag" != "$before_tag" ]; then
      pass "054: restart shows the new tag"
    else
      fail "054: restart kept tag $before_tag"
    fi
  else
    fail "054: release start for the declared environment probe failed"
  fi
  scripts/autonomous stop --target "$t" >/dev/null 2>&1

  # Row 10: stop --purge removes every target image of the segment.
  scripts/autonomous stop --target "$t" --purge >/dev/null 2>&1
  if [ -z "$(docker image ls -q "$repo_name")" ]; then
    pass "row 10: stop --purge removed the target images"
  else
    fail "row 10: target images remain after --purge"
  fi
  engine_teardown "$t" "$proj"
}

# Feature 055: capabilities in the target image against a real engine (quickstart table,
# scenarios a-j). Needs the release image built WITHOUT
# capability flags (`scripts/autonomous build --release`): scenario a checks absence on it.
# Scenario b downloads three browsers (network access, a few hundred MB). Not part of `all`.
# Feature 059: [run] defaults in the target file against a real container. Needs the release
# image (scripts/autonomous build --release). No network beyond the image build. Not part of `all`.
run_defaults() {
  echo "== Run defaults in the target file (feature 059) =="
  AUTONOMOUS_SECRET_KEY_BASE="${AUTONOMOUS_SECRET_KEY_BASE:-$(python3 -c 'import secrets; print(secrets.token_hex(32))')}"
  export AUTONOMOUS_SECRET_KEY_BASE
  XDG_CONFIG_HOME="$(mktemp -d)"
  export XDG_CONFIG_HOME
  printf '%s\n' "$XDG_CONFIG_HOME" >>"$smoke_list"

  t="$(make_target run-defaults)"
  t="$(cd "$t" && pwd -P)"
  cat >"$t/.autonomous.toml" <<'TOML'
version = 1

[run]
plan_stack = ["Python 3 (standard library only)"]

[run.models]
implement = "sonnet"

[run.analyze]
auto_remediation_threshold = "critical"
TOML
  git -C "$t" add -A
  git -C "$t" -c user.name=smoke -c user.email=smoke@example.com commit -q -m "run defaults"

  # Row 1: valid [run] starts; file values apply inside the container.
  port="$(free_port)"
  out="$(scripts/autonomous release --target "$t" --port "$port" 2>&1)" && rc=0 || rc=$?
  if [ "$rc" != 0 ]; then
    fail "row 1: start (exit $rc): $(printf '%s' "$out" | tail -n 4)"
    purge_target "$t"
    return
  fi
  applied="$(rpc_val '{Autonomous.Config.plan_stack(), Autonomous.Config.model_for(:implement)}')"
  if [ "$applied" = '{["Python 3 (standard library only)"], "sonnet"}' ]; then
    pass "row 1: plan_stack and implement model come from the file"
  else
    fail "row 1: applied values were: $applied"
  fi

  # Row 2: the snapshot is captured at boot and absent from the OS env (no session inherits it).
  os_env="$(rpc_val 'System.get_env("AUTONOMOUS_RUN_DEFAULTS")')"
  captured="$(rpc_val 'Application.get_env(:autonomous, :run_defaults) != nil')"
  if [ "$os_env" = nil ] && [ "$captured" = true ]; then
    pass "row 2: AUTONOMOUS_RUN_DEFAULTS captured and removed from the OS env"
  else
    fail "row 2: os_env=$os_env captured=$captured"
  fi

  # Row 3: Configuration labels the declared settings `file`, the rest `default`.
  page="$(curl -fsS "http://127.0.0.1:$port/config" 2>/dev/null || true)"
  n_file="$(printf '%s' "$page" | grep -o 'data-source="file"' | wc -l | tr -d ' ')"
  if [ "$n_file" = 3 ]; then
    pass "row 3: Configuration shows three settings sourced from the file"
  else
    fail "row 3: expected 3 data-source=\"file\" labels, saw $n_file"
  fi
  scripts/autonomous stop --target "$t" >/dev/null 2>&1

  # Row 4: an invalid value refuses the start (exit 2) and creates nothing.
  printf 'version = 1\n[run.analyze]\nauto_remediation_threshold = "nope"\n' >"$t/.autonomous.toml"
  git -C "$t" add -A
  git -C "$t" -c user.name=smoke -c user.email=smoke@example.com commit -q -m "invalid run defaults"
  before="$(docker ps -aq | wc -l | tr -d ' ')|$(docker network ls -q | wc -l | tr -d ' ')|$(docker volume ls -q | wc -l | tr -d ' ')"
  out="$(scripts/autonomous release --target "$t" --port "$(free_port)" 2>&1)" && rc=0 || rc=$?
  after="$(docker ps -aq | wc -l | tr -d ' ')|$(docker network ls -q | wc -l | tr -d ' ')|$(docker volume ls -q | wc -l | tr -d ' ')"
  if [ "$rc" = 2 ] && printf '%s' "$out" | grep -q 'run.analyze.auto_remediation_threshold' \
    && printf '%s' "$out" | grep -q 'nothing was started; fix .autonomous.toml and retry' && [ "$before" = "$after" ]; then
    pass "row 4: invalid [run] exited 2, named the key, created nothing"
  else
    fail "row 4: exit $rc, before=$before after=$after"
  fi
  purge_target "$t"
}

# Feature 066: harness routing against a real container. Needs the release image (scripts/autonomous
# build --release). No agent session is started. Not part of `all`.
harness_routing() {
  echo "== Harness routing (feature 066) =="
  AUTONOMOUS_SECRET_KEY_BASE="${AUTONOMOUS_SECRET_KEY_BASE:-$(python3 -c 'import secrets; print(secrets.token_hex(32))')}"
  export AUTONOMOUS_SECRET_KEY_BASE
  XDG_CONFIG_HOME="$(mktemp -d)"
  export XDG_CONFIG_HOME
  printf '%s\n' "$XDG_CONFIG_HOME" >>"$smoke_list"

  t="$(make_target harness-routing)"
  t="$(cd "$t" && pwd -P)"
  cat >"$t/.autonomous.toml" <<'TOML'
version = 1

[run.harness]
default = "claude"
implement = "claude"
TOML
  git -C "$t" add -A
  git -C "$t" -c user.name=smoke -c user.email=smoke@example.com commit -q -m "harness routes"

  # Row 1: the catalog loads and the file's route is captured at boot.
  port="$(free_port)"
  out="$(scripts/autonomous release --target "$t" --port "$port" 2>&1)" && rc=0 || rc=$?
  if [ "$rc" != 0 ]; then
    fail "row 1: start (exit $rc): $(printf '%s' "$out" | tail -n 4)"
    purge_target "$t"
    return
  fi
  applied="$(rpc_val 'inspect({Autonomous.HarnessCatalog.names(), Autonomous.Config.harness_default(), Autonomous.HarnessRoute.resolve(:implement, %{harness_routes: Autonomous.Config.harness_routes()})}, width: :infinity)')"
  if [ "$applied" = '"{[\"claude\"], \"claude\", \"claude\"}"' ]; then
    pass "row 1: catalog lists claude and the file route is applied"
  else
    fail "row 1: catalog/route values were: $applied"
  fi

  # Row 2: a harness with no usable credential refuses with the variable names, never a value.
  refusal="$(rpc_val 'inspect(Autonomous.HarnessReadiness.check("claude", env: %{}, home: "/nonexistent", enforce?: true, status: fn _ -> {:ok, %{installed: true, compatible: true}} end), width: :infinity)')"
  if printf '%s' "$refusal" | grep -q 'harness_credentials_missing' \
    && printf '%s' "$refusal" | grep -q 'CLAUDE_CODE_OAUTH_TOKEN' \
    && ! printf '%s' "$refusal" | grep -q 'sk-ant-'; then
    pass "row 2: readiness refusal names the credential variables and no value"
  else
    fail "row 2: refusal was: $refusal"
  fi
  scripts/autonomous stop --target "$t" >/dev/null 2>&1

  # Row 3: an unknown harness refuses the start (exit 2) and creates nothing.
  printf 'version = 1\n[run.harness]\nimplement = "nope"\n' >"$t/.autonomous.toml"
  git -C "$t" add -A
  git -C "$t" -c user.name=smoke -c user.email=smoke@example.com commit -q -m "unknown harness"
  before="$(docker ps -aq | wc -l | tr -d ' ')|$(docker network ls -q | wc -l | tr -d ' ')|$(docker volume ls -q | wc -l | tr -d ' ')"
  out="$(scripts/autonomous release --target "$t" --port "$(free_port)" 2>&1)" && rc=0 || rc=$?
  after="$(docker ps -aq | wc -l | tr -d ' ')|$(docker network ls -q | wc -l | tr -d ' ')|$(docker volume ls -q | wc -l | tr -d ' ')"
  if [ "$rc" = 2 ] && printf '%s' "$out" | grep -q 'run.harness.implement' \
    && printf '%s' "$out" | grep -q 'nothing was started; fix .autonomous.toml and retry' && [ "$before" = "$after" ]; then
    pass "row 3: unknown harness exited 2, named the key, created nothing"
  else
    fail "row 3: exit $rc, before=$before after=$after"
  fi
  purge_target "$t"
}

capabilities() {
  echo "== Capabilities in the target image (feature 055) =="
  AUTONOMOUS_SECRET_KEY_BASE="${AUTONOMOUS_SECRET_KEY_BASE:-$(python3 -c 'import secrets; print(secrets.token_hex(32))')}"
  export AUTONOMOUS_SECRET_KEY_BASE
  XDG_CONFIG_HOME="$(mktemp -d)"
  export XDG_CONFIG_HOME
  printf '%s\n' "$XDG_CONFIG_HOME" >>"$smoke_list"

  # Since 064 the base never carries a capability; this asserts it, so scenario a's variables can
  # only come from the target layers.
  for base_ref in autonomous-dev:local autonomous-release:local; do
    baked="$(docker image inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$base_ref" 2>/dev/null \
      | grep -E '^(PLAYWRIGHT_|ANDROID_|NODE_PATH=)' | cut -d= -f1 | tr '\n' ' ')"
    if [ -n "$baked" ]; then
      fail "precondition: $base_ref was built with capability flags (carries: $baked); rebuild it with scripts/autonomous build --release (feature 064: the base carries no capability)"
      return 0
    fi
  done

  t="$(make_target capabilities)"
  t="$(cd "$t" && pwd -P)"
  seg="$(basename "$(instance_dir_of "$t")")"
  repo_name="autonomous-target-$seg"
  commit_target() {
    git -C "$t" add -A
    git -C "$t" -c user.name=smoke -c user.email=smoke@example.com commit -q -m "$1"
  }
  write_caps() { # write_caps <[image.capabilities] lines>
    printf 'version = 1\n\n[image.capabilities]\n%s\n' "$1" >"$t/.autonomous.toml"
    commit_target "capabilities: $1"
  }
  target_image_ref() { docker image ls --format '{{.Repository}}:{{.Tag}}' "$repo_name" | head -n1; }
  in_target_image() { # in_target_image <command>
    docker run --rm --user "$(id -u):$(id -g)" --entrypoint sh "$(target_image_ref)" -c "$1"
  }

  # a: no capability -> no recipe variable and no browser directory from the target layers.
  commit_target "start from the committed minimal file"
  out="$(scripts/autonomous release --target "$t" --port "$(free_port)" 2>&1)" && rc=0 || rc=$?
  if [ "$rc" = 0 ] && [ -n "$(target_image_ref)" ] \
    && [ -z "$(in_target_image 'env | grep -E "PLAYWRIGHT|ANDROID|NODE_PATH" || true')" ] \
    && in_target_image 'test ! -e /opt/ms-playwright'; then
    pass "a: no capability -> no PLAYWRIGHT/ANDROID/NODE_PATH variable, no /opt/ms-playwright"
  else
    fail "a: exit $rc: $(printf '%s' "$out" | tail -n 3)"
  fi
  scripts/autonomous stop --target "$t" >/dev/null 2>&1

  # b: web = { playwright = "1.49.1" } -> three browsers launch, version is 1.49.1.
  write_caps 'web = { playwright = "1.49.1" }'
  out="$(scripts/autonomous release --target "$t" --port "$(free_port)" 2>&1)" && rc=0 || rc=$?
  launched="$(in_target_image 'cd /tmp && node -e "
    const p = require(\"playwright\");
    (async () => { for (const n of [\"chromium\", \"firefox\", \"webkit\"]) {
      const b = await p[n].launch(); await b.close(); console.log(n); } })()
  " 2>&1' | tr '\n' ' ')"
  version="$(in_target_image 'playwright --version' 2>/dev/null | tr -d '\r')"
  if [ "$rc" = 0 ] && [ "$launched" = "chromium firefox webkit " ] && printf '%s' "$version" | grep -q '1.49.1' \
    && printf '%s' "$out" | grep -q 'step     capability: web (playwright 1.49.1)'; then
    pass "b: web = 1.49.1 -> chromium, firefox and webkit launch; playwright --version 1.49.1"
  else
    fail "b: exit $rc, launched='$launched', version='$version'"
  fi
  scripts/autonomous stop --target "$t" >/dev/null 2>&1

  # c: invalid declarations -> exit 2, both violations named, nothing started.
  write_caps 'web = { playwright = "^1.49" }
gpu = true'
  before="$(docker ps -aq | wc -l | tr -d ' ')|$(docker network ls -q | wc -l | tr -d ' ')|$(docker volume ls -q | wc -l | tr -d ' ')"
  out="$(scripts/autonomous release --target "$t" --port "$(free_port)" 2>&1)" && rc=0 || rc=$?
  after="$(docker ps -aq | wc -l | tr -d ' ')|$(docker network ls -q | wc -l | tr -d ' ')|$(docker volume ls -q | wc -l | tr -d ' ')"
  if [ "$rc" = 2 ] && printf '%s' "$out" | grep -q 'image.capabilities.web.playwright: must be an exact version' \
    && printf '%s' "$out" | grep -q 'image.capabilities.gpu: unknown key' && [ "$before" = "$after" ]; then
    pass "c: invalid declarations exit 2, name both keys, create nothing"
  else
    fail "c: exit $rc, before=$before after=$after"
  fi

  # d: docker = true, no flag -> sidecar ready, a container runs inside the session; with
  # the local engine image removed first the start builds it (FR-014a).
  write_caps 'docker = true'
  docker image rm autonomous-engine:local >/dev/null 2>&1 || true
  out="$(scripts/autonomous console --target "$t" --port "$(free_port)" 2>&1)" && rc=0 || rc=$?
  ran="$(docker compose -p "autonomous-$seg" exec -T console docker run --rm hello-world 2>&1 | grep -c 'Hello from Docker' || true)"
  if [ "$rc" = 0 ] && [ "$ran" -ge 1 ] \
    && printf '%s' "$out" | grep -q 'image    autonomous-engine:local building'; then
    pass "d: docker = true -> engine image built, sidecar ready, hello-world runs"
  else
    fail "d: exit $rc, hello-world matches=$ran: $(printf '%s' "$out" | tail -n 3)"
  fi
  scripts/autonomous stop --target "$t" >/dev/null 2>&1

  # e: docker = false -> no engine container.
  write_caps 'docker = false'
  out="$(scripts/autonomous console --target "$t" --port "$(free_port)" 2>&1)" && rc=0 || rc=$?
  engines="$(docker ps -q --filter "label=com.docker.compose.project=autonomous-$seg" \
    --filter label=com.docker.compose.service=engine | wc -l | tr -d ' ')"
  if [ "$rc" = 0 ] && [ "$engines" = 0 ]; then
    pass "e: docker = false -> no engine container"
  else
    fail "e: exit $rc, engine containers=$engines"
  fi
  scripts/autonomous stop --target "$t" >/dev/null 2>&1

  # f: docker = true plus --docker -> retired refusal (exit 2) naming the key, nothing created.
  write_caps 'docker = true'
  before="$(docker ps -aq | wc -l | tr -d ' ')|$(docker network ls -q | wc -l | tr -d ' ')|$(docker volume ls -q | wc -l | tr -d ' ')"
  out="$(scripts/autonomous console --target "$t" --port "$(free_port)" --docker 2>&1)" && rc=0 || rc=$?
  after="$(docker ps -aq | wc -l | tr -d ' ')|$(docker network ls -q | wc -l | tr -d ' ')|$(docker volume ls -q | wc -l | tr -d ' ')"
  if [ "$rc" = 2 ] && printf '%s' "$out" | grep -q 'retired option(s) --docker: declare image.capabilities.docker' \
    && [ "$before" = "$after" ]; then
    pass "f: docker = true plus --docker -> exit 2 naming image.capabilities.docker, nothing created"
  else
    fail "f: exit $rc, before=$before after=$after: $(printf '%s' "$out" | tail -n 2)"
  fi

  # g: --viewer without desktop = true -> exit 2, nothing new exists.
  write_caps 'docker = false'
  count_state() {
    printf '%s|%s|%s|%s' "$(docker ps -aq | wc -l | tr -d ' ')" "$(docker network ls -q | wc -l | tr -d ' ')" \
      "$(docker volume ls -q | wc -l | tr -d ' ')" "$(docker image ls -q "$repo_name" | wc -l | tr -d ' ')"
  }
  before="$(count_state)"
  out="$(scripts/autonomous console --target "$t" --port "$(free_port)" --viewer 2>&1)" && rc=0 || rc=$?
  after="$(count_state)"
  if [ "$rc" = 2 ] && printf '%s' "$out" | grep -q 'image.capabilities.desktop' && [ "$before" = "$after" ]; then
    pass "g: --viewer without desktop = true -> exit 2, nothing created"
  else
    fail "g: exit $rc, before=$before after=$after"
  fi

  # h: desktop = true with --viewer -> the noVNC URL answers.
  write_caps 'desktop = true'
  out="$(scripts/autonomous console --target "$t" --port "$(free_port)" --viewer 2>&1)" && rc=0 || rc=$?
  viewer_url="$(scripts/autonomous viewer --target "$t" 2>/dev/null | grep -o 'http[^ ]*' | head -n1)"
  if [ "$rc" = 0 ] && [ -n "$viewer_url" ] && curl -fsS -o /dev/null --max-time 10 "$viewer_url"; then
    pass "h: desktop = true -> viewer URL $viewer_url answers"
  else
    fail "h: exit $rc, viewer='$viewer_url'"
  fi
  scripts/autonomous stop --target "$t" >/dev/null 2>&1

  # i: android = true -> /dev/kvm in the container on a KVM host; absent with android off.
  if [ -c /dev/kvm ] && [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
    write_caps 'android = true'
    out="$(scripts/autonomous console --target "$t" --port "$(free_port)" 2>&1)" && rc=0 || rc=$?
    with_kvm="$(docker compose -p "autonomous-$seg" exec -T console sh -c 'test -c /dev/kvm && echo yes' 2>/dev/null || true)"
    scripts/autonomous stop --target "$t" >/dev/null 2>&1
    write_caps 'android = false'
    scripts/autonomous console --target "$t" --port "$(free_port)" >/dev/null 2>&1 || true
    without_kvm="$(docker compose -p "autonomous-$seg" exec -T console sh -c 'test -c /dev/kvm && echo yes' 2>/dev/null || true)"
    if [ "$rc" = 0 ] && [ "$with_kvm" = yes ] && [ -z "$without_kvm" ]; then
      pass "i: android = true -> /dev/kvm present; android = false -> absent"
    else
      fail "i: exit $rc, with='$with_kvm' without='$without_kvm'"
    fi
    scripts/autonomous stop --target "$t" >/dev/null 2>&1
  else
    echo "SKIP i: this host has no usable /dev/kvm (not run, not passed)"
  fi

  # j: a recipe edit rebuilds only a target that uses the recipe (changed: capabilities / reused).
  write_caps 'web = { playwright = "1.49.1" }'
  scripts/autonomous release --target "$t" --port "$(free_port)" >/dev/null 2>&1 || true
  scripts/autonomous stop --target "$t" >/dev/null 2>&1
  web_sh=scripts/capabilities/web.sh
  android_sh=scripts/capabilities/android.sh
  smoke_tmp_web="$(mktemp)" && cp "$web_sh" "$smoke_tmp_web"
  smoke_tmp_android="$(mktemp)" && cp "$android_sh" "$smoke_tmp_android"
  restore_recipes() {
    cp "$smoke_tmp_web" "$web_sh"
    cp "$smoke_tmp_android" "$android_sh"
    rm -f "$smoke_tmp_web" "$smoke_tmp_android"
  }
  trap 'restore_recipes; exit 130' EXIT INT TERM
  printf '# smoke edit\n' >>"$web_sh"
  out_web="$(scripts/autonomous release --target "$t" --port "$(free_port)" 2>&1)" && rc_web=0 || rc_web=$?
  scripts/autonomous stop --target "$t" >/dev/null 2>&1
  printf '# smoke edit\n' >>"$android_sh"
  out_android="$(scripts/autonomous release --target "$t" --port "$(free_port)" 2>&1)" && rc_android=0 || rc_android=$?
  scripts/autonomous stop --target "$t" >/dev/null 2>&1
  restore_recipes
  trap - EXIT INT TERM
  if [ "$rc_web" = 0 ] && printf '%s' "$out_web" | grep -q 'building (changed: capabilities)' \
    && [ "$rc_android" = 0 ] && printf '%s' "$out_android" | grep -q 'image .*reused'; then
    pass "j: web.sh edit -> building (changed: capabilities); android.sh edit with web only -> reused"
  else
    fail "j: web rc=$rc_web android rc=$rc_android: $(printf '%s' "$out_web$out_android" | grep 'image ' | tail -n 3)"
  fi

  scripts/autonomous stop --target "$t" --purge >/dev/null 2>&1
  purge_target "$t"
}

registries() {
  echo "== Private registries (feature 060) =="
  AUTONOMOUS_SECRET_KEY_BASE="${AUTONOMOUS_SECRET_KEY_BASE:-$(python3 -c 'import secrets; print(secrets.token_hex(32))')}"
  export AUTONOMOUS_SECRET_KEY_BASE
  XDG_CONFIG_HOME="$(mktemp -d)"
  export XDG_CONFIG_HOME
  printf '%s\n' "$XDG_CONFIG_HOME" >>"$smoke_list"

  token="smoke-token-$(python3 -c 'import secrets; print(secrets.token_hex(8))')"
  export AUTONOMOUS_REGISTRY_TOKEN_SMOKE="$token"
  gw="$(docker network inspect bridge --format '{{(index .IPAM.Config 0).Gateway}}' 2>/dev/null)"
  [ -n "$gw" ] || { skip "no docker bridge gateway"; return; }
  rport="$(free_port)"
  www="$(mktemp -d)"
  printf '%s\n' "$www" >>"$smoke_list"
  printf 'pkg-content\n' >"$www/pkg"
  # Throwaway registry: serves ./pkg only with `Authorization: Bearer $token`.
  TOKEN="$token" python3 - "$www" "$rport" <<'PY' &
import http.server, os, sys
os.chdir(sys.argv[1])
class H(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.headers.get("Authorization") != "Bearer " + os.environ["TOKEN"]:
            self.send_response(401); self.end_headers(); return
        super().do_GET()
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(("0.0.0.0", int(sys.argv[2])), H).serve_forever()
PY
  rpid=$!
  sleep 1
  trap 'kill "$rpid" 2>/dev/null; cleanup' EXIT

  t="$(make_target registries)"
  t="$(cd "$t" && pwd -P)"
  seg="$(basename "$(instance_dir_of "$t")")"
  repo_name="autonomous-target-$seg"
  write_target() { # write_target <manager run line>
    cat >"$t/.autonomous.toml" <<TOML
version = 1

[[registry]]
name = "smoke"
ecosystem = "npm"
url = "http://$gw:$rport/"

[[image.manager]]
name = "fixture"
install = ["mkdir -p /opt/toolchain/fixture"]
run = [$1]
TOML
    git -C "$t" add -A
    git -C "$t" -c user.name=smoke -c user.email=smoke@example.com commit -q -m "registry fixture"
  }
  ensure() { python3 scripts/target_image.py ensure --repo "$t" --segment "$seg" --base "$IMAGE" --state-root "$HOME/.autonomous" 2>&1; }

  # Row 1: refusal before anything exists (exit 85, no value printed).
  before="$(docker ps -aq | wc -l | tr -d ' ')|$(docker network ls -q | wc -l | tr -d ' ')|$(docker volume ls -q | wc -l | tr -d ' ')"
  write_target '"true"'
  out="$(env -u AUTONOMOUS_REGISTRY_TOKEN_SMOKE scripts/autonomous console --target "$t" --port "$(free_port)" 2>&1)" && rc=0 || rc=$?
  after="$(docker ps -aq | wc -l | tr -d ' ')|$(docker network ls -q | wc -l | tr -d ' ')|$(docker volume ls -q | wc -l | tr -d ' ')"
  if [ "$rc" = 85 ] && printf '%s' "$out" | grep -q 'AUTONOMOUS_REGISTRY_TOKEN_SMOKE is not set' && [ "$before" = "$after" ]; then
    pass "row 1: unset token refuses with exit 85 and creates nothing"
  else
    fail "row 1: exit $rc, resources $before -> $after"
  fi

  # Row 2: success build; masked log; zero layer hits.
  write_target '"curl -fsS -H \"Authorization: Bearer $AUTONOMOUS_REGISTRY_TOKEN_SMOKE\" http://'"$gw:$rport"'/pkg -o /opt/toolchain/fixture/pkg && echo \"$AUTONOMOUS_REGISTRY_TOKEN_SMOKE\""'
  out="$(ensure)" && rc=0 || rc=$?
  tag="$(printf '%s' "$out" | tail -n1)"
  log="$HOME/.autonomous/target-images/$seg/build.log"
  hits="$(docker save "$tag" 2>/dev/null | grep -c -a "$token" || true)"
  if [ "$rc" = 0 ] && ! grep -q "$token" "$log" && grep -q '\[masked:AUTONOMOUS_REGISTRY_TOKEN_SMOKE\]' "$log" \
    && ! printf '%s' "$out" | grep -q "$token" && [ "$hits" = 0 ]; then
    pass "row 2: build succeeded; log masked; 0 layer hits"
  else
    fail "row 2: exit $rc, layer hits $hits"
  fi

  # Row 3: a step that leaks the token into the image -> exit 84, image absent.
  write_target '"printf \"//x/:_authToken=%s\\n\" \"$AUTONOMOUS_REGISTRY_TOKEN_SMOKE\" > /root/.npmrc"'
  images_before="$(docker image ls -q "$repo_name" | sort | tr '\n' ' ')"
  out="$(ensure)" && rc=0 || rc=$?
  if [ "$rc" = 84 ] && printf '%s' "$out" | grep -q 'registry token check' && ! printf '%s' "$out" | grep -q "$token" \
    && [ "$(docker image ls -q "$repo_name" | sort | tr '\n' ' ')" = "$images_before" ]; then
    pass "row 3: layer leak refused with exit 84; image removed; no value printed"
  else
    fail "row 3: exit $rc"
  fi

  # Row 4: failing step that echoed the token -> masked tail and log.
  write_target '"echo \"$AUTONOMOUS_REGISTRY_TOKEN_SMOKE\"; false"'
  out="$(ensure)" && rc=0 || rc=$?
  if [ "$rc" = 84 ] && ! printf '%s' "$out" | grep -q "$token" && ! grep -q "$token" "$log"; then
    pass "row 4: failing build masked in tail and log"
  else
    fail "row 4: exit $rc"
  fi

  # Row 5: running instance: sessions get the token, sidecar does not, records stay masked.
  write_target '"true"'
  printf '\n[image.capabilities]\ndocker = true\n' >>"$t/.autonomous.toml"
  git -C "$t" add -A
  git -C "$t" -c user.name=smoke -c user.email=smoke@example.com commit -q -m "enable docker"
  port="$(free_port)"
  out="$(scripts/autonomous release --target "$t" --port "$port" 2>&1)" && rc=0 || rc=$?
  if [ "$rc" != 0 ]; then
    fail "row 5: start (exit $rc): $(printf '%s' "$out" | tail -n 4)"
  else
    has="$(rpc_val 'System.get_env("AUTONOMOUS_REGISTRY_TOKEN_SMOKE") != nil')"
    declared="$(rpc_val 'Autonomous.DeclaredEnvironment.current() |> elem(1) |> Map.get(:registries) |> length()')"
    page="$(curl -fsS "http://127.0.0.1:$port/config" 2>/dev/null || true)"
    if [ "$has" = true ] && [ "$declared" = 1 ] && ! printf '%s' "$page" | grep -q "$token" \
      && printf '%s' "$page" | grep -q 'data-declared-env-registry="smoke"'; then
      pass "row 5: session env has the token; Configuration lists the registry without it"
    else
      fail "row 5: env=$has declared=$declared"
    fi
    leaked="$(docker ps -q --filter "label=com.docker.compose.service=engine" | while read -r c; do docker inspect "$c" --format '{{json .Config.Env}}'; done | grep -c REGISTRY_TOKEN || true)"
    [ "$leaked" = 0 ] && pass "row 5: sidecar env has no registry token" || fail "row 5: sidecar env leaks"
  fi
  scripts/autonomous stop --target "$t" >/dev/null 2>&1
  purge_target "$t"
  kill "$rpid" 2>/dev/null
}

init_pr() {
  echo "== init opens a pull request (feature 062) =="
  repo="${AUTONOMOUS_INIT_PR_SMOKE_REPO:-}"
  if [ -z "$repo" ] || [ "${SMOKE_AGENT:-0}" != 1 ]; then
    skip "init-pr needs a disposable GitHub repo (AUTONOMOUS_INIT_PR_SMOKE_REPO=<owner/repo>) and SMOKE_AGENT=1"
    return
  fi
  AUTONOMOUS_SECRET_KEY_BASE="${AUTONOMOUS_SECRET_KEY_BASE:-$(python3 -c 'import secrets; print(secrets.token_hex(32))')}"
  export AUTONOMOUS_SECRET_KEY_BASE
  # Keep the host gh login visible: the wrapper resolves it from GH_CONFIG_DIR or XDG_CONFIG_HOME.
  GH_CONFIG_DIR="${GH_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/gh}"
  export GH_CONFIG_DIR
  XDG_CONFIG_HOME="$(mktemp -d)"
  export XDG_CONFIG_HOME
  printf '%s\n' "$XDG_CONFIG_HOME" >>"$smoke_list"
  work="$(mktemp -d)"
  printf '%s\n' "$work" >>"$smoke_list"
  t="$work/init-pr-target"
  git clone -q "git@github.com:$repo.git" "$t" || { fail "clone $repo"; return; }
  t="$(cd "$t" && pwd -P)"
  main_before="$(git -C "$t" rev-parse main)"
  head_before="$(git -C "$t" symbolic-ref HEAD)"

  out="$(scripts/autonomous init --target "$t" ${SMOKE_LOGIN:-} 2>&1)" && rc=0 || rc=$?
  [ "$rc" = 0 ] && pass "run 1 exits 0" || { fail "run 1 exit $rc: $(printf '%s' "$out" | tail -n 6)"; purge_target "$t"; return; }
  url="$(printf '%s' "$out" | grep -oE 'https://github.com/[^ ]+/pull/[0-9]+' | head -n1)"
  [ -n "$url" ] && pass "pull request printed ($url)" || { fail "no pull request URL"; purge_target "$t"; return; }
  files="$(gh pr view "$url" --json files --jq '.files[].path')"
  [ "$files" = ".autonomous.toml" ] && pass "only .autonomous.toml changed" || fail "files: $files"
  body="$(gh pr view "$url" --json body --jq .body)"
  # `Proof` always; `Managers` only when the file declares one (an undeclared section is omitted).
  file="$(git -C "$t" show autonomous-init:.autonomous.toml 2>/dev/null)"
  if printf '%s' "$file" | grep -q '^\[\[image.manager\]\]'; then
    printf '%s' "$body" | grep -q 'Managers' && printf '%s' "$body" | grep -q 'Proof' \
      && pass "body has Managers and Proof" || fail "body lacks Managers or Proof"
  else
    printf '%s' "$body" | grep -q 'Proof' && ! printf '%s' "$body" | grep -q 'Managers' \
      && pass "body has Proof and no Managers section (the file declares no manager)" \
      || fail "body lacks Proof or invents a Managers section"
  fi

  printf '%s' "$out" | grep -qE '^autonomous: cost +\$[0-9.]+ \((reported|estimate)\)' \
    && pass "cost line printed" || fail "no cost line"

  seg="$(AUTONOMOUS_REPO="$t" AUTONOMOUS_ROOT="$HOME/.autonomous" \
    mise exec -- mix autonomous.instance --repo "$t" --root "$HOME/.autonomous" --format segment 2>/dev/null | tail -n1)"
  tag="$(docker images --format '{{.Repository}}:{{.Tag}}' "autonomous-target-$seg" | head -n1)"
  [ -n "$tag" ] && pass "target image exists ($tag)" || fail "no target image for $seg"

  [ "$(git -C "$t" rev-parse main)" = "$main_before" ] && [ "$(git -C "$t" symbolic-ref HEAD)" = "$head_before" ] \
    && [ -z "$(git -C "$t" status --porcelain)" ] \
    && pass "operator checkout and main unchanged" || fail "checkout changed"

  mn="$HOME/.autonomous/instances/$seg/mnesia"
  if [ -d "$mn" ] && ls "$mn" 2>/dev/null | grep -q .; then
    fail "instance mnesia dir exists: $mn"
  else
    pass "no run record (no store opened)"
  fi

  # Printed conversations exist, 0600, with a ## section per table in the last message. The
  # conversation file is JSONL: a `##` heading sits after an escaped newline in a text body.
  convs="$(printf '%s\n' "$out" | sed -n 's/^autonomous:   //p')"
  [ -n "$convs" ] && ok=1 || ok=0
  for c in $convs; do
    [ -f "$c" ] && [ "$(stat -c %a "$c")" = 600 ] || ok=0
  done
  [ "$ok" = 1 ] && grep -qF '\n## ' $convs \
    && pass "conversations exist, mode 0600, with ## sections" || fail "conversations: $convs"

  out2="$(scripts/autonomous init --target "$t" ${SMOKE_LOGIN:-} 2>&1)" && rc=0 || rc=$?
  [ "$rc" = 92 ] && printf '%s' "$out2" | grep -qF "$url" \
    && pass "run 2 exits 92 naming the same URL" || fail "run 2 exit $rc"

  gh pr close "$url" >/dev/null 2>&1
  git -C "$t" branch -D autonomous-init >/dev/null 2>&1
  out3="$(scripts/autonomous init --target "$t" ${SMOKE_LOGIN:-} 2>&1)" && rc=0 || rc=$?
  [ "$rc" = 87 ] && printf '%s' "$out3" | grep -q 'origin/autonomous-init' \
    && pass "run 3 exits 87 naming origin/autonomous-init" || fail "run 3 exit $rc"

  git -C "$t" push -q origin --delete autonomous-init >/dev/null 2>&1
  purge_target "$t"
}

init() {
  echo "== init refuses a remote that is not on GitHub (features 061, 062) =="
  # Since 062 `init` opens a pull request, so it needs a GitHub remote. A fixture whose `origin` is
  # a local bare repository is refused at the pull request lookup with exit 88 (FR-013), before
  # any worktree, branch, session or image exists. No agent session runs, so this costs nothing;
  # the full flow (agent, commit, pull request) is `init-pr`.
  AUTONOMOUS_SECRET_KEY_BASE="${AUTONOMOUS_SECRET_KEY_BASE:-$(python3 -c 'import secrets; print(secrets.token_hex(32))')}"
  export AUTONOMOUS_SECRET_KEY_BASE
  # Keep the host gh login visible (a missing login is exit 90, a different refusal).
  GH_CONFIG_DIR="${GH_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/gh}"
  export GH_CONFIG_DIR
  XDG_CONFIG_HOME="$(mktemp -d)"
  export XDG_CONFIG_HOME
  printf '%s\n' "$XDG_CONFIG_HOME" >>"$smoke_list"

  work="$(mktemp -d)"
  printf '%s\n' "$work" >>"$smoke_list"
  t="$work/init-target"
  cp -r test/fixtures/init_target "$t"
  git -C "$t" init -q -b main
  # The remote must be reachable from the container, which mounts the target (and so its .git).
  remote="$t/.git/smoke-remote.git"
  git init -q --bare -b main "$remote"
  git -C "$t" add -A
  git -C "$t" -c user.name=smoke -c user.email=smoke@example.com commit -q -m "fixture"
  git -C "$t" remote add origin "$remote"
  git -C "$t" push -q origin main
  t="$(cd "$t" && pwd -P)"
  main_before="$(git -C "$t" rev-parse main)"
  head_before="$(git -C "$t" symbolic-ref HEAD)"

  out="$(scripts/autonomous init --target "$t" ${SMOKE_LOGIN:-} 2>&1)" && rc=0 || rc=$?
  [ "$rc" = 88 ] && printf '%s' "$out" | grep -q 'origin' \
    && pass "init exits 88 naming the remote" || fail "init exit $rc: $(printf '%s' "$out" | tail -n 3)"

  [ -z "$(git -C "$t" branch --list autonomous-init)" ] && [ "$(git -C "$t" worktree list | wc -l)" = 1 ] \
    && pass "no branch and no worktree were created" || fail "init left a branch or worktree"
  [ "$(git -C "$t" rev-parse main)" = "$main_before" ] && [ "$(git -C "$t" symbolic-ref HEAD)" = "$head_before" ] \
    && [ -z "$(git -C "$t" status --porcelain)" ] \
    && pass "operator checkout and main unchanged" || fail "checkout changed"
  printf '%s' "$out" | grep -q '^autonomous: conversations' \
    && fail "a session ran" || pass "no session ran (no conversations line)"

  seg="$(AUTONOMOUS_REPO="$t" AUTONOMOUS_ROOT="$HOME/.autonomous" \
    mise exec -- mix autonomous.instance --repo "$t" --root "$HOME/.autonomous" --format segment 2>/dev/null | tail -n1)"
  if [ -n "$(docker images --format '{{.Repository}}' "autonomous-target-$seg" 2>/dev/null)" ]; then
    fail "a target image exists for $seg"
  else
    pass "no target image was built"
  fi
  mn="$HOME/.autonomous/instances/$seg/mnesia"
  if [ -d "$mn" ] && ls "$mn" 2>/dev/null | grep -q .; then
    fail "instance mnesia dir exists: $mn"
  else
    pass "no run record (no store opened)"
  fi
  purge_target "$t"
}

# Feature 064 (quickstart section 2, SC-001): every retired flag and the Playwright variable are
# refused by the real wrapper with exit 2 and the right file key; nothing is created. No target
# image or running instance is needed (the refusal precedes every docker call).
retired_flags() {
  echo "== Retired build flags (feature 064) =="
  rf_t="$(make_target retired-flags)"
  rf_state() {
    { docker ps -aq; docker images -q; docker network ls -q; docker volume ls -q; } | sort | tr '\n' ' '
  }
  rf_before="$(rf_state)"
  rf_case() { # rf_case <expected message fragment> <wrapper args...>
    rf_want="$1"; shift
    rf_out="$(scripts/autonomous "$@" 2>&1)" && rf_rc=0 || rf_rc=$?
    if [ "$rf_rc" = 2 ] && printf '%s' "$rf_out" | grep -qF -- "$rf_want"; then
      pass "$* -> exit 2, names $rf_want"
    else
      fail "$* -> exit $rf_rc: $(printf '%s' "$rf_out" | head -n 1)"
    fi
  }
  rf_case 'image.capabilities.web' build --web
  rf_case 'image.capabilities.desktop' build --desktop
  rf_case 'image.capabilities.android' build --android
  rf_case 'image.capabilities.docker' build --docker
  rf_case 'image.apt' build --apt libpq-dev
  rf_case 'image.apt' build --apt=libpq-dev
  rf_case 'image.capabilities.docker' shell --target "$rf_t" --docker
  rf_case 'image.capabilities.docker' console --target "$rf_t" --docker
  rf_case 'image.capabilities.docker' release --target "$rf_t" --docker
  rf_case 'image.capabilities.android' release --target "$rf_t" --published edge --android
  rf_case 'image.apt' release --target "$rf_t" --published edge --apt x
  rf_case 'image.capabilities.web, image.apt, image.capabilities.docker' build --web --apt x --docker
  rf_out="$(PLAYWRIGHT_VERSION=1.49.1 scripts/autonomous build 2>&1)" && rf_rc=0 || rf_rc=$?
  if [ "$rf_rc" = 2 ] && printf '%s' "$rf_out" | grep -qF 'image.capabilities.web = { playwright = "X.Y.Z" }'; then
    pass "PLAYWRIGHT_VERSION=... build -> exit 2, names image.capabilities.web"
  else
    fail "PLAYWRIGHT_VERSION build -> exit $rf_rc: $(printf '%s' "$rf_out" | head -n 1)"
  fi
  rf_out="$(scripts/autonomous stop --target "$rf_t" --web 2>&1)" && rf_rc=0 || rf_rc=$?
  if [ "$rf_rc" = 2 ] && printf '%s' "$rf_out" | grep -qF "unknown option '--web'"; then
    pass "stop --web -> unknown option, exit 2"
  else
    fail "stop --web -> exit $rf_rc: $(printf '%s' "$rf_out" | head -n 1)"
  fi
  rf_after="$(rf_state)"
  if [ "$rf_before" = "$rf_after" ]; then
    pass "no container, image, network or volume was created or removed"
  else
    fail "docker state changed during the refusals"
  fi
}

section="${1:-all}"
published_ref="${2:-${SMOKE_PUBLISHED:-}}"
published_args=""
[ -z "$published_ref" ] || published_args="--published $published_ref"
case "$section" in
  us1) us1 ;;
  us2) us2 ;;
  us3) us3 ;;
  us4) us4 ;;
  us5) us5 ;;
  us6) us6 ;;
  secrets) secrets ;;
  trust) trust ;;
  sysdeps) sysdeps ;;
  acp-adapter) acp_adapter ;;
  conversation) conversation ;;
  volumes) volumes ;;
  engine) engine ;;
  publish-auth) publish_auth ;;
  published-identity) published_identity ;;
  target-image) target_image ;;
  capabilities) capabilities ;;
  retired-flags) retired_flags ;;
  run-defaults) run_defaults ;;
  harness-routing) harness_routing ;;
  registries) registries ;;
  init) init ;;
  init-pr) init_pr ;;
  all) us1; us2; us3; us4; us5; us6; secrets; trust; sysdeps; conversation; volumes; engine; publish_auth; retired_flags ;;
  *) echo "usage: scripts/container-smoke.sh [us1|us2|us3|us4|us5|us6|secrets|trust|sysdeps|acp-adapter|conversation|volumes|engine|publish-auth|published-identity|target-image|capabilities|retired-flags|run-defaults|harness-routing|registries|init|init-pr] [<published ref>]" >&2; exit 2 ;;
esac

echo
if [ "$fails" -eq 0 ]; then echo "smoke: all checks passed"; else echo "smoke: $fails check(s) FAILED"; exit 1; fi
