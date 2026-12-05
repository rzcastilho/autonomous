#!/bin/sh
# Headless runtime check for a built orchestrator image (feature 049,
# contracts/runtime-check.md). One subcommand per reported step; each prints
# "ok <step> ..." or "FAIL <step>: <cause>" and exits 0 / 1.
#
#   prepare dev <image>          fill the dev image's deps/_build volumes (network)
#   start   <kind> <image>       start the container, network none, no credentials
#   entrypoint <kind>            wait for the HTTP endpoint on 127.0.0.1:4000
#   browsers   <kind>            launch chromium, firefox, webkit headless
#   display    <kind>            virtual display :99 is up
#   viewer     <kind>            noVNC page answers on 127.0.0.1:6080
#   identity   <kind>            account lookups resolve under the kind's identity (050)
#   worktree   <kind>            git worktree add/commit/remove; files owned by the identity (050)
#   stop       <kind>            logs, remove container/volumes/fixture; always 0
#   build   fixture <dir> <base> build the target image from the fixture target (056)
#   manager fixture <tool>       manager tool resolves on the session PATH and runs (056)
#   package fixture <pkg>        apt package from the target file is installed (056)
#   docker  fixture              docker, compose and buildx clients answer, no daemon (056)
#   minimal release|release-any  the published base holds no capability and the base tools (057)
#
# <kind> is dev | release | release-any | fixture. release-any runs the release image under
# AUTONOMOUS_CHECK_ANY_IDENTITY (default 1003:1004: non-root, not 1000:1000), feature 050.
# fixture runs the target image built from test/fixtures/ci_target under the same identity
# (feature 056); `start fixture` takes no image, it uses the tag `build fixture` recorded.
# Every output line carries "<kind> (<uid>:<gid>)".

# Never mounts credentials, sockets or a login; never publishes ports.
set -u

UID_GID="1000:1000"
KIND=""
LABEL=""
BASE="${RUNNER_TEMP:-/tmp}/autonomous-runtime-check"
TIMEOUT="${AUTONOMOUS_CHECK_TIMEOUT:-300}"
VOL_BUILD="autonomous-ci-build"
VOL_DEPS="autonomous-ci-deps"

usage() {
  echo "usage: $0 prepare dev <image> | start <kind> <image> | start fixture | entrypoint|browsers|display|viewer|identity|worktree|stop <kind> | build fixture <dir> <base> | manager fixture <tool> | package fixture <pkg> | docker fixture | minimal release|release-any   (kind: dev|release|release-any|fixture)" >&2
  exit 2
}

# One word of [A-Za-z0-9._+-]; anything else is a usage error (feature 056).
valid_word() {
  case "$1" in
    "" | *[!A-Za-z0-9._+-]*) return 1 ;;
  esac
  return 0
}

state_dir() { printf '%s/%s' "$BASE" "$1"; }

fail() { # step cause
  echo "FAIL $1 $LABEL: $2"
  exit 1
}

pass() { # step detail
  echo "ok $1 $LABEL: $2"
}

# Sets KIND, UID_GID and LABEL; every subcommand calls it first.
check_kind() {
  case "$1" in
    dev | release) UID_GID="1000:1000" ;;
    release-any | fixture) UID_GID="${AUTONOMOUS_CHECK_ANY_IDENTITY:-1003:1004}" ;;
    *) usage ;;
  esac
  KIND="$1"
  LABEL="$KIND ($UID_GID)"
}

# docker exec with the account shim the entrypoint generated for an unknown uid
# (the entrypoint's exports are not part of the container's configured env).
dexec() { # container cmd...
  _c="$1"
  shift
  if docker exec "$_c" test -f /tmp/autonomous-nss/passwd >/dev/null 2>&1; then
    docker exec -e LD_PRELOAD=libnss_wrapper.so \
      -e NSS_WRAPPER_PASSWD=/tmp/autonomous-nss/passwd \
      -e NSS_WRAPPER_GROUP=/tmp/autonomous-nss/group \
      -e HOME=/home/autonomous -e USER=autonomous "$_c" "$@"
  else
    docker exec "$_c" "$@"
  fi
}

container_of() { # kind -> name (empty when none)
  cat "$(state_dir "$1")/container" 2>/dev/null || true
}

# Own the fixture as the kind's in-container identity, via sudo if needed.
own_fixture() {
  [ "$(id -u):$(id -g)" = "$UID_GID" ] && return 0
  chown -R "$UID_GID" "$@" 2>/dev/null ||
    sudo -n chown -R "$UID_GID" "$@" 2>/dev/null ||
    return 1
}

make_fixture() { # kind -> sets REPO ROOT
  dir="$(state_dir "$1")"
  # A fixture left by an earlier run is owned by the kind's identity: remove via sudo when needed.
  # Kind fixture keeps `image`, `segment` and `state/` that `build fixture` wrote (056).
  if [ "$1" = fixture ]; then
    rm -rf "$dir/repo" "$dir/root" 2>/dev/null || sudo -n rm -rf "$dir/repo" "$dir/root" 2>/dev/null || return 1
  else
    rm -rf "$dir" 2>/dev/null || sudo -n rm -rf "$dir" 2>/dev/null || return 1
  fi
  mkdir -p "$dir/repo" "$dir/root" || return 1
  git init -q "$dir/repo" || return 1
  git -C "$dir/repo" -c user.name=ci -c user.email=ci@example.invalid \
    commit -q --allow-empty -m "fixture" || return 1
  own_fixture "$dir/repo" "$dir/root" || return 1
  REPO="$dir/repo"
  ROOT="$dir/root"
}

random_hex64() {
  od -An -N32 -tx1 /dev/urandom | tr -d ' \n'
}

cmd_prepare() {
  [ "$1" = dev ] && [ $# -eq 2 ] || usage
  image="$2"
  check_kind dev
  make_fixture dev || fail prepare "cannot create the fixture repository"
  checkout="${GITHUB_WORKSPACE:-$PWD}"
  docker volume create "$VOL_BUILD" >/dev/null 2>&1
  docker volume create "$VOL_DEPS" >/dev/null 2>&1
  if out="$(docker run --rm --user "$UID_GID" --hostname autonomous \
    -v "$checkout:/workspace" \
    -v "$VOL_BUILD:/workspace/_build" -v "$VOL_DEPS:/workspace/deps" \
    -v "$REPO:$REPO" -v "$ROOT:$ROOT" \
    -e "AUTONOMOUS_REPO=$REPO" -e "AUTONOMOUS_ROOT=$ROOT" \
    -e AUTONOMOUS_SERVICE=dev \
    "$image" identity 2>&1)"; then
    pass prepare "dependencies fetched and identity derived"
  else
    printf '%s\n' "$out" | tail -n 30
    fail prepare "image identity failed"
  fi
}

cmd_start() {
  kind="$1"
  check_kind "$kind"
  if [ "$kind" = release-any ] || [ "$kind" = fixture ]; then
    case "$UID_GID" in
      *[!0-9:]* | "" | :* | *: | *:*:*) fail start "identity must be <uid>:<gid>, numeric" ;;
      *:*) ;;
      *) fail start "identity must be <uid>:<gid>, numeric" ;;
    esac
    case "$UID_GID" in
      0:* | *:0 | 1000:1000) fail start "$kind needs a non-root identity other than 1000:1000" ;;
    esac
  fi
  if [ "$kind" = fixture ]; then
    # The image is the tag `build fixture` recorded; there is nothing to pass (056).
    image="$(cat "$(state_dir fixture)/image" 2>/dev/null || true)"
    [ -n "$image" ] || fail start "no fixture image recorded (run build first)"
  else
    image="$2"
  fi
  # `prepare dev` already built (and handed to the kind's identity) the dev fixture; reuse it.
  dir="$(state_dir "$kind")"
  if [ "$kind" = dev ] && [ -d "$dir/repo/.git" ] && [ -d "$dir/root" ]; then
    REPO="$dir/repo"
    ROOT="$dir/root"
  else
    make_fixture "$kind" || fail start "cannot create the fixture repository"
  fi
  name="autonomous-ci-$kind"
  # The entrypoint refuses the display variables without Xvfb, so only the fixture, which
  # builds the desktop capability in, asks for the viewer (feature 057).
  viewer_env=""
  [ "$kind" = fixture ] && viewer_env="-e AUTONOMOUS_DISPLAY_VIEWER=1"
  docker rm -f "$name" >/dev/null 2>&1 || true

  if [ "$kind" = dev ]; then
    checkout="${GITHUB_WORKSPACE:-$PWD}"
    if cid="$(docker run -d --name "$name" --network none --hostname autonomous \
      --user "$UID_GID" --init --shm-size 1g \
      -v "$checkout:/workspace" \
      -v "$VOL_BUILD:/workspace/_build" -v "$VOL_DEPS:/workspace/deps" \
      -v "$REPO:$REPO" -v "$ROOT:$ROOT" \
      -e "AUTONOMOUS_REPO=$REPO" -e "AUTONOMOUS_ROOT=$ROOT" \
      -e PHX_SERVER=true \
      -e AUTONOMOUS_SERVICE=dev -e "AUTONOMOUS_IMAGE=$image" \
      "$image" console 2>&1)"; then :; else
      printf '%s\n' "$cid" | tail -n 30
      fail start "docker run failed for $image"
    fi
  else
    secret="$(random_hex64)"
    if cid="$(docker run -d --name "$name" --network none --hostname autonomous \
      --user "$UID_GID" --init --shm-size 1g \
      -v "$REPO:$REPO" -v "$ROOT:$ROOT" \
      -e "AUTONOMOUS_REPO=$REPO" -e "AUTONOMOUS_ROOT=$ROOT" \
      -e PHX_SERVER=true $viewer_env \
      -e AUTONOMOUS_SERVICE=release -e "AUTONOMOUS_IMAGE=$image" \
      -e "AUTONOMOUS_SECRET_KEY_BASE=$secret" \
      "$image" release 2>&1)"; then :; else
      printf '%s\n' "$cid" | tail -n 30
      fail start "docker run failed for $image"
    fi
  fi
  printf '%s\n' "$name" >"$(state_dir "$kind")/container"
  pass start "container $name"
}

# Fails when the container is gone or exited.
require_running() { # step kind
  name="$(container_of "$2")"
  [ -n "$name" ] || fail "$1" "no container recorded (run start first)"
  status="$(docker inspect -f '{{.State.Status}} {{.State.ExitCode}}' "$name" 2>/dev/null || true)"
  case "$status" in
    exited* | dead* | "")
      docker logs --tail 30 "$name" 2>&1 | tail -n 30
      fail "$1" "container is not running (${status:-unknown})"
      ;;
  esac
}

# Every package of the committed default list (scripts/apt/base-packages, recorded
# in the image at /etc/autonomous/base-apt-packages) is installed.
BASE_PACKAGES_SCRIPT='
f=/etc/autonomous/base-apt-packages
[ -f "$f" ] || { echo "no $f in the image"; exit 1; }
missing=""
for p in $(grep -Ev "^[[:space:]]*(#|$)" "$f"); do
  dpkg-query -W -f="\${Status}" "$p" 2>/dev/null | grep -q "install ok installed" \
    || missing="${missing:+$missing }$p"
done
[ -z "$missing" ] || { echo "default packages not installed: $missing"; exit 1; }
'

check_base_packages() { # container
  if ! out="$(docker exec "$1" sh -c "$BASE_PACKAGES_SCRIPT" 2>&1)"; then
    fail entrypoint "${out:-default package check failed}"
  fi
}

cmd_entrypoint() {
  kind="$1"
  check_kind "$kind"
  name="$(container_of "$kind")"
  [ -n "$name" ] || fail entrypoint "no container recorded (run start first)"
  waited=0
  while :; do
    if docker exec "$name" curl -sS -o /dev/null http://127.0.0.1:4000/ >/dev/null 2>&1; then
      check_base_packages "$name"
      pass entrypoint "HTTP endpoint answered after ${waited}s; default packages installed"
      return 0
    fi
    status="$(docker inspect -f '{{.State.Status}} {{.State.ExitCode}}' "$name" 2>/dev/null || true)"
    case "$status" in
      exited* | dead*)
        docker logs --tail 30 "$name" 2>&1 | tail -n 30
        fail entrypoint "container exited (${status})"
        ;;
    esac
    if [ "$waited" -ge "$TIMEOUT" ]; then
      docker logs --tail 30 "$name" 2>&1 | tail -n 30
      fail entrypoint "no HTTP answer within ${TIMEOUT}s"
    fi
    sleep 2
    waited=$((waited + 2))
  done
}

BROWSER_SCRIPT='
const { chromium, firefox, webkit } = require("playwright");
const label = process.argv[1] || "";
(async () => {
  let bad = 0;
  for (const [name, type] of [["chromium", chromium], ["firefox", firefox], ["webkit", webkit]]) {
    try {
      const b = await type.launch({ headless: true });
      const p = await b.newPage();
      await p.goto("data:text/html,<title>ok</title>");
      const t = await p.title();
      await b.close();
      if (t === "ok") console.log("ok browsers " + name + " " + label);
      else { console.log("FAIL browsers " + name + " " + label + ": title was " + JSON.stringify(t)); bad = 1; }
    } catch (e) {
      console.log("FAIL browsers " + name + " " + label + ": " + String(e.message || e).split("\n")[0]);
      bad = 1;
    }
  }
  process.exit(bad);
})();
'

cmd_browsers() {
  kind="$1"
  check_kind "$kind"
  require_running browsers "$kind"
  name="$(container_of "$kind")"
  dexec "$name" node -e "$BROWSER_SCRIPT" "$LABEL"
  rc=$?
  [ "$rc" -eq 0 ] || exit 1
}

cmd_display() {
  kind="$1"
  check_kind "$kind"
  require_running display "$kind"
  name="$(container_of "$kind")"
  if docker exec "$name" sh -c 'xdpyinfo -display :99 >/dev/null 2>&1 || test -S /tmp/.X11-unix/X99'; then
    pass display "virtual display :99 is up"
  else
    fail display "virtual display :99 is not available"
  fi
}

cmd_viewer() {
  kind="$1"
  check_kind "$kind"
  require_running viewer "$kind"
  name="$(container_of "$kind")"
  if docker exec "$name" curl -fsS -o /dev/null http://127.0.0.1:6080/vnc.html; then
    pass viewer "noVNC page answered on 6080"
  else
    fail viewer "noVNC page did not answer on 6080"
  fi
}

# One ok/FAIL line per probe under the kind's identity (contracts/image-identity.md).
cmd_identity() {
  kind="$1"
  check_kind "$kind"
  require_running identity "$kind"
  name="$(container_of "$kind")"
  bad=0
  probe() { # label expect cmd...
    _p="$1"
    _want="$2"
    shift 2
    if _out="$(dexec "$name" "$@" 2>&1)"; then
      if [ -n "$_want" ] && [ "$_out" != "$_want" ]; then
        echo "FAIL identity $LABEL: $_p: expected '$_want', got '$_out'"
        bad=1
      else
        pass identity "$_p"
      fi
    else
      echo "FAIL identity $LABEL: $_p: $(printf '%s' "$_out" | head -n 1)"
      bad=1
    fi
  }
  probe "id -un" autonomous id -un
  probe "getent passwd" "" sh -c 'getent passwd "$(id -u)"'
  probe "home writable" "" sh -c 'test -w "$HOME"'
  probe "node os.userInfo" "" node -e 'require("os").userInfo()'
  probe "python getpass" "" python3 -c 'import getpass; getpass.getuser()'
  probe "ssh -G" "" ssh -G github.com
  # strict ident wants a name and an email; pin both, the probe is that git runs here.
  probe "git ident" "" env GIT_COMMITTER_NAME=ci GIT_COMMITTER_EMAIL=ci@example.invalid git var GIT_COMMITTER_IDENT
  [ "$bad" -eq 0 ] || exit 1
}

cmd_worktree() {
  kind="$1"
  check_kind "$kind"
  require_running worktree "$kind"
  name="$(container_of "$kind")"
  dir="$(state_dir "$kind")"
  repo="$dir/repo"
  root="$dir/root"
  out="$(dexec "$name" sh -c '
    set -e
    git -C "$1" worktree add -q -b ci/check "$2/wt"
    echo check > "$2/wt/ci-check.txt"
    git -C "$2/wt" add ci-check.txt
    git -C "$2/wt" -c user.name=ci -c user.email=ci@example.invalid commit -q -m check
    git -C "$1" worktree remove --force "$2/wt"
  ' sh "$repo" "$root" 2>&1)" || {
    printf '%s\n' "$out" | tail -n 20
    fail worktree "git worktree cycle failed"
  }
  if printf '%s' "$out" | grep -Eq 'unsafe repository|dubious ownership|unable to look up current user'; then
    printf '%s\n' "$out" | tail -n 20
    fail worktree "git reported an ownership or account problem"
  fi
  ref="$repo/.git/refs/heads/ci/check"
  [ -e "$ref" ] || fail worktree "branch ci/check was not created"
  got="$(stat -c %u:%g "$ref")"
  [ "$got" = "$UID_GID" ] || fail worktree "branch ref is owned by $got, expected $UID_GID"
  inst="$(find "$root" -name instance.json 2>/dev/null | head -n 1)"
  [ -n "$inst" ] || fail worktree "no instance record under the state root"
  got="$(stat -c %u:%g "$inst")"
  [ "$got" = "$UID_GID" ] || fail worktree "instance record is owned by $got, expected $UID_GID"
  pass worktree "worktree cycle ok; files owned by $UID_GID"
}

cmd_stop() {
  kind="$1"
  check_kind "$kind"
  name="$(container_of "$kind")"
  if [ -n "$name" ]; then
    docker logs --tail 30 "$name" 2>&1 | tail -n 30
    docker rm -f "$name" >/dev/null 2>&1
  fi
  if [ "$kind" = dev ]; then
    docker volume rm -f "$VOL_BUILD" "$VOL_DEPS" >/dev/null 2>&1
  fi
  dir="$(state_dir "$kind")"
  if [ "$kind" = fixture ]; then
    # Remove every target image of this run's segment, built or half built (056).
    seg="$(cat "$dir/segment" 2>/dev/null || true)"
    if [ -n "$seg" ]; then
      ids="$(docker image ls -q \
        --filter "label=dev.autonomous.kind=target-image" \
        --filter "label=dev.autonomous.segment=$seg" 2>/dev/null || true)"
      # shellcheck disable=SC2086
      [ -z "$ids" ] || docker image rm -f $ids >/dev/null 2>&1 || true
    fi
  fi
  # The fixture is owned by the kind's identity; remove via sudo when needed.
  rm -rf "$dir" 2>/dev/null || sudo -n rm -rf "$dir" 2>/dev/null
  pass stop ""
  exit 0
}

# Build the target image from the fixture target file on top of the base image (056).
# target_image.py prints the tag on stdout and every human line on stderr.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TARGET_IMAGE_PY="${AUTONOMOUS_CHECK_TARGET_IMAGE_PY:-$SCRIPT_DIR/../target_image.py}"

cmd_build() { # fixture <dir> <base>
  check_kind "$1"
  dir="$(cd "$2" && pwd)"
  base_image="$3"
  sdir="$(state_dir fixture)"
  segment="ci-fixture-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-0}"
  mkdir -p "$sdir/state" || fail build "cannot create the state directory $sdir"
  rm -f "$sdir/image"
  # Recorded before the build so `stop` can remove a half built image set.
  printf '%s\n' "$segment" >"$sdir/segment"
  tag="$(python3 -I "$TARGET_IMAGE_PY" ensure --repo "$dir" --segment "$segment" \
    --base "$base_image" --state-root "$sdir/state")"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "FAIL build $LABEL: target image build failed (exit $rc)"
    exit 1
  fi
  tag="$(printf '%s' "$tag" | tail -n 1)"
  [ -n "$tag" ] || fail build "target image build printed no tag"
  printf '%s\n' "$tag" >"$sdir/image"
  pass build "image $tag"
}

# The first <tool> on $AUTONOMOUS_TARGET_PATH:$PATH, resolved and run under the kind's identity.
MANAGER_SCRIPT='
tool="$1"
oldifs=$IFS
IFS=:
found=""
for d in $(printf "%s:%s" "$AUTONOMOUS_TARGET_PATH" "$PATH"); do
  [ -n "$d" ] || continue
  if [ -e "$d/$tool" ]; then found="$d/$tool"; break; fi
done
IFS=$oldifs
[ -n "$found" ] || { echo "MISSING"; exit 10; }
[ -x "$found" ] || { echo "NOTEXEC $found"; exit 11; }
"$found" >/dev/null 2>&1
rc=$?
[ "$rc" -eq 0 ] || { echo "EXIT $rc $found"; exit 12; }
echo "$found"
'

cmd_manager() { # fixture <tool>
  check_kind "$1"
  tool="$2"
  require_running manager "$KIND"
  name="$(container_of "$KIND")"
  out="$(dexec "$name" sh -c "$MANAGER_SCRIPT" sh "$tool" 2>&1)"
  rc=$?
  case "$rc" in
    0) pass manager "$tool resolved to $(printf '%s' "$out" | tail -n 1)" ;;
    10) fail manager "$tool not on the session PATH" ;;
    11) fail manager "$tool is not executable by $UID_GID" ;;
    12) fail manager "$tool exited $(printf '%s' "$out" | tail -n 1 | cut -d' ' -f2)" ;;
    *) fail manager "$tool check failed: $(printf '%s' "$out" | head -n 1)" ;;
  esac
}

cmd_package() { # fixture <pkg>
  check_kind "$1"
  pkg="$2"
  require_running package "$KIND"
  name="$(container_of "$KIND")"
  if out="$(docker exec "$name" dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null)" &&
    printf '%s' "$out" | grep -q "install ok installed"; then
    pass package "$pkg is installed"
  else
    fail package "$pkg is not installed"
  fi
}

# docker, compose and buildx clients answer; no daemon, no network.
cmd_docker() { # fixture
  check_kind "$1"
  require_running docker "$KIND"
  name="$(container_of "$KIND")"
  bad=0
  for comp in docker compose buildx; do
    case "$comp" in
      docker) set -- docker --version ;;
      compose) set -- docker compose version ;;
      buildx) set -- docker buildx version ;;
    esac
    if out="$(dexec "$name" "$@" 2>&1)"; then
      pass docker "$comp $(printf '%s' "$out" | head -n 1)"
    else
      echo "FAIL docker $LABEL: $comp: $(printf '%s' "$out" | head -n 1)"
      bad=1
    fi
  done
  [ "$bad" -eq 0 ] || exit 1
}

# Feature 057 (contracts/runtime-check.md): one line per group, "<group> ok|FAIL <detail>".
# Absence groups name what they found; `present` names what is missing. The `env` group is
# read host-side from the image config. MINIMAL_PROBE marks the script for the test stub.
MINIMAL_SCRIPT='
# MINIMAL_PROBE
emit() { printf "%s %s %s\n" "$1" "$2" "$3"; }
absent() {
  g="$1"; shift; hit=""
  for x in "$@"; do
    case "$x" in
      /*) if [ -e "$x" ]; then hit="${hit:+$hit }$x"; fi ;;
      *) p="$(command -v "$x" 2>/dev/null || true)"; if [ -n "$p" ]; then hit="${hit:+$hit }$p"; fi ;;
    esac
  done
  if [ -z "$hit" ]; then emit "$g" ok none; else emit "$g" FAIL "found: $hit"; fi
}
absent browsers /opt/ms-playwright playwright chromium chromium-browser google-chrome firefox
absent container-client docker /usr/local/lib/docker/cli-plugins /etc/autonomous/container-engine
absent display Xvfb x11vnc websockify
absent android /opt/android sdkmanager emulator
absent sudo sudo /etc/sudoers.d/autonomous-agent-root
absent toolchain mise /opt/mise
miss=""
for x in git gh claude claude-agent-acp node python3 ssh; do
  command -v "$x" >/dev/null 2>&1 || miss="${miss:+$miss }$x"
done
for f in /etc/ssh/github_known_hosts /etc/autonomous/base-apt-packages; do
  [ -e "$f" ] || miss="${miss:+$miss }$f"
done
if [ -z "$miss" ]; then emit present ok "git gh claude claude-agent-acp node python3 ssh, host keys, package record"; else emit present FAIL "missing: $miss"; fi
'

MINIMAL_ENV_NAMES='PLAYWRIGHT_BROWSERS_PATH|PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD|NODE_PATH|ANDROID_HOME|ANDROID_SDK_ROOT|ANDROID_AVD_HOME'

cmd_minimal() { # release|release-any
  case "${1:-}" in release | release-any) ;; *) usage ;; esac
  check_kind "$1"
  require_running minimal "$KIND"
  name="$(container_of "$KIND")"
  out="$(dexec "$name" sh -c "$MINIMAL_SCRIPT" 2>&1)"
  set_env="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$name" 2>/dev/null |
    sed 's/=.*//' | grep -E "^($MINIMAL_ENV_NAMES)\$" | tr '\n' ' ' | sed 's/ $//')"
  bad=0
  for g in browsers container-client display android sudo toolchain env present; do
    if [ "$g" = env ]; then
      if [ -z "$set_env" ]; then st=ok det=none; else st=FAIL det="set: $set_env"; fi
    else
      ln="$(printf '%s\n' "$out" | grep "^$g " | head -n 1)"
      if [ -z "$ln" ]; then
        st=FAIL det="no result from the probe"
      else
        rest="${ln#"$g "}"
        st="${rest%% *}"
        det="${rest#* }"
      fi
    fi
    echo "$st minimal $LABEL: $g $det"
    [ "$st" = ok ] || bad=1
  done
  [ "$bad" -eq 0 ] || exit 1
}

[ $# -ge 1 ] || usage
sub="$1"
shift
case "$sub" in
  prepare) [ $# -eq 2 ] || usage; cmd_prepare "$@" ;;
  start)
    if [ "${1:-}" = fixture ]; then [ $# -eq 1 ] || usage; else [ $# -eq 2 ] || usage; fi
    cmd_start "$@"
    ;;
  entrypoint) [ $# -eq 1 ] || usage; cmd_entrypoint "$@" ;;
  browsers) [ $# -eq 1 ] || usage; cmd_browsers "$@" ;;
  display) [ $# -eq 1 ] || usage; cmd_display "$@" ;;
  viewer) [ $# -eq 1 ] || usage; cmd_viewer "$@" ;;
  identity) [ $# -eq 1 ] || usage; cmd_identity "$@" ;;
  worktree) [ $# -eq 1 ] || usage; cmd_worktree "$@" ;;
  stop) [ $# -eq 1 ] || usage; cmd_stop "$@" ;;
  build)
    [ $# -eq 3 ] && [ "$1" = fixture ] && [ -f "$2/.autonomous.toml" ] || usage
    cmd_build "$@"
    ;;
  manager)
    [ $# -eq 2 ] && [ "$1" = fixture ] && valid_word "$2" || usage
    cmd_manager "$@"
    ;;
  package)
    [ $# -eq 2 ] && [ "$1" = fixture ] && valid_word "$2" || usage
    cmd_package "$@"
    ;;
  docker)
    [ $# -eq 1 ] && [ "$1" = fixture ] || usage
    cmd_docker "$@"
    ;;
  minimal)
    [ $# -eq 1 ] || usage
    cmd_minimal "$@"
    ;;
  *) usage ;;
esac
