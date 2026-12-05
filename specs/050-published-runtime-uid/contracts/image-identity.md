# Contract: image behaviour under an arbitrary identity

## Release (and `base`-derived) image

Build-time (Dockerfile, every build — local and published):

- `base`: install `libnss-wrapper`; after `useradd`, `chmod 1777 /home/autonomous`.
- `release`: `chmod -R a+rX /app` (readable by any UID, incl. `releases/COOKIE`); `/app/tmp` exists, mode `1777`.
- No other ownership or mode change; `toolchain`/`dev` unchanged.

Runtime (entrypoint step `account_identity`, first step, before `derive_identity`):

```text
if getent passwd "$(id -u)" succeeds:      no-op (local builds, 1000 on published)
else:
  write /tmp/autonomous-nss/{passwd,group}  (data-model.md)
  export LD_PRELOAD=libnss_wrapper.so NSS_WRAPPER_PASSWD=… NSS_WRAPPER_GROUP=…
  [ "$HOME" = / ] || [ -z "$HOME" ]  =>  export HOME=/home/autonomous USER=autonomous
```

Failure to write the files or a missing `libnss_wrapper.so` → `die` naming the
UID:GID (fail loud; never start a half-working instance).

Guarantees under any non-root UID:GID (FR-005, FR-006):

| Probe | Expected |
|---|---|
| `id -un` | `autonomous` |
| `getent passwd "$(id -u)"` | the generated line, home `/home/autonomous` |
| `test -w "$HOME"` | true |
| `node -e 'require("os").userInfo()'` | exit 0 |
| `python3 -c 'import getpass; getpass.getuser()'` | exit 0 |
| `ssh -G github.com` | exit 0 |
| `git var GIT_COMMITTER_IDENT` (no user config) | exit 0 |
| `su` / any setuid binary | still reads `/etc/passwd` (preload ignored) |

## Engine image

Build-time (`engine` stage): `apk add --no-cache su-exec`;
`COPY --chmod=0755 scripts/engine-identity.sh /usr/local/bin/engine-identity.sh`.
`USER ${UID}` and the upstream entrypoint stay the default (local path unused).

`engine-identity.sh` (busybox `sh`), run as root only through
`compose.published-engine.yaml`:

| Step | Action | On failure |
|---|---|---|
| 1 | validate `AUTONOMOUS_ENGINE_UID`/`GID`: numeric, non-zero | exit 1, `engine identity <uid>:<gid> refused: the engine sidecar must not run as root` (or `…: not numeric`) |
| 2 | recreate `rootless` with that UID/GID if different (reuse group by GID) | exit 1 naming the command |
| 3 | ensure `rootless:100000:65536` in `/etc/subuid`, `/etc/subgid` | exit 1 |
| 4 | `mkdir -p -m 0700 /run/user/<uid>`, chown; export `XDG_RUNTIME_DIR`, `HOME=/home/rootless` | exit 1 |
| 5 | chown (non-recursive) `/home/rootless`, `.local`, `.local/share`; storage root only if empty | exit 1 |
| 6 | `exec su-exec rootless dockerd-entrypoint.sh "$@"` | — |

The daemon never runs as root; the agent services are unchanged
(`network_mode: service:engine`, no added privilege — FR-016).

## Labels (bake `_published`)

Add `"dev.autonomous.identity" = "any"`; keep `UID`/`GID` args and the uid/gid
labels at `1000`. Guard: `ci_bake_guard_test` asserts the label and that no
`USER root`/`user:` reaches the release or dev stage.
