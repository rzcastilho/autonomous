#!/bin/sh
# Root prelude for the published engine sidecar (feature 050, research R4/R5).
# Runs as root ONLY through compose.published-engine.yaml, in the one container that is
# already privileged, then drops to the `rootless` account re-created with the operator's
# ids before exec'ing the upstream entrypoint: the daemon never runs as root.
# Contract: specs/050-published-runtime-uid/contracts/image-identity.md
#
# The ETC/RUN/HOME overrides exist for the hermetic test only; defaults are the real paths.
set -eu

uid="${AUTONOMOUS_ENGINE_UID:-}"
gid="${AUTONOMOUS_ENGINE_GID:-}"
etc="${ENGINE_IDENTITY_ETC:-/etc}"
run_root="${ENGINE_IDENTITY_RUN:-/run/user}"
home="${ENGINE_IDENTITY_HOME:-/home/rootless}"

refuse() {
  echo "engine identity ${uid}:${gid} refused: $1" >&2
  exit 1
}

step() {
  "$@" || {
    echo "engine identity ${uid}:${gid} failed: $*" >&2
    exit 1
  }
}

# 1. Validate before any change.
case "$uid" in '' | *[!0-9]*) refuse "not numeric" ;; esac
case "$gid" in '' | *[!0-9]*) refuse "not numeric" ;; esac
if [ "$uid" -eq 0 ] || [ "$gid" -eq 0 ]; then
  refuse "the engine sidecar must not run as root"
fi

# 2. Re-create `rootless` with the operator's ids (reusing a group that has the gid).
cur_uid="$(id -u rootless 2>/dev/null || true)"
cur_gid="$(id -g rootless 2>/dev/null || true)"
if [ "$cur_uid" != "$uid" ] || [ "$cur_gid" != "$gid" ]; then
  [ -z "$cur_uid" ] || step deluser rootless
  delgroup rootless 2>/dev/null || true
  grp="$(getent group "$gid" | cut -d: -f1 || true)"
  if [ -z "$grp" ]; then
    grp=rootless
    step addgroup -g "$gid" "$grp"
  fi
  step adduser -D -h "$home" -u "$uid" -G "$grp" rootless
fi

# 3. Subordinate id ranges for rootlesskit's newuidmap.
for f in subuid subgid; do
  grep -q '^rootless:' "$etc/$f" 2>/dev/null ||
    step sh -c "echo 'rootless:100000:65536' >> '$etc/$f'"
done

# 4. Runtime dir for the daemon socket.
step mkdir -p -m 0700 "$run_root/$uid"
step chown "$uid:$gid" "$run_root/$uid"
export XDG_RUNTIME_DIR="$run_root/$uid"
export HOME="$home"

# 5. Ownership: non-recursive on the home chain; storage root only when still empty
#    (a fresh named volume is initialised from the build-time uid 1000 directory).
storage="$home/.local/share/docker"
step mkdir -p "$home/.local/share"
step chown "$uid:$gid" "$home" "$home/.local" "$home/.local/share"
if [ -d "$storage" ] && [ -z "$(ls -A "$storage" 2>/dev/null)" ]; then
  step chown "$uid:$gid" "$storage"
fi

# 6. Drop to the account and hand over to the upstream entrypoint.
exec su-exec rootless dockerd-entrypoint.sh "$@"
