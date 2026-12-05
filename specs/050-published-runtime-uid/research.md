# Research: Published Images for Any Host Identity

Phase 0 output for `specs/050-published-runtime-uid/plan.md`. Each entry:
Decision, Rationale, Alternatives considered.

## R1. Account lookup for a UID with no `/etc/passwd` entry (agent container)

**Decision**: The image installs `libnss-wrapper` (Debian package, `base` stage).
The entrypoint's first step (`account_identity`) runs `getent passwd "$(id -u)"`.
When it succeeds (every local build, and a 1000:1000 host on a published image) the
step is a no-op. When it fails, the step writes `passwd` and `group` files under
`/tmp/autonomous-nss/` — a copy of the image's files with the baked `autonomous`
entry replaced by `autonomous:x:<uid>:<gid>:autonomous:/home/autonomous:/bin/bash`
and, when the GID is unknown, a group line `autonomous-<gid>:x:<gid>:` — then exports
`LD_PRELOAD=libnss_wrapper.so`, `NSS_WRAPPER_PASSWD`, `NSS_WRAPPER_GROUP`, sets
`HOME=/home/autonomous` and `USER=autonomous` when Docker gave `HOME=/`, and
continues. Every later process (the release node, `git`, `ssh`, `node`, the agent
CLI, `python3`) inherits the variables and resolves the operator's UID to a name
and home.

**Rationale**: Docker adds no account entry for `--user <uid>:<gid>`. Without one,
OpenSSH exits (`No user exists for uid`), git cannot build a default identity,
Node's `os.userInfo()` throws, and `HOME` is `/`. `nss_wrapper` answers those
lookups from a per-instance file without making any system file writable. The
dynamic loader ignores `LD_PRELOAD` for setuid binaries, so `su` (setuid in
Debian's `util-linux`) still reads the real `/etc/passwd`: no privilege path is
added (FR-016).

**Alternatives considered**:

- Group- or world-writable `/etc/passwd` (OpenShift pattern): a session could add
  a UID-0 entry with no password and `su` to root. Rejected (FR-016).
- Host-generated `passwd` bind-mounted over `/etc/passwd`: the wrapper would need
  the image's own file first (an extra container start) and would replace the
  system entries. Rejected: more moving parts, same result.
- Only setting `HOME`: SSH, git default identity and Node user lookups still fail.
  Rejected (FR-005).
- Root-started entrypoint that creates the user and drops: excluded for the agent
  container by the spec.

## R2. Home directory under an arbitrary identity

**Decision**: `base` sets `/home/autonomous` to mode `1777` after `useradd`.
`HOME` stays `/home/autonomous` (R1 points the generated entry there), so every
fixed path keeps working: the `--with-login` mounts
(`/home/autonomous/.claude`, `/home/autonomous/.claude.host.json`), the CLI config
seed and workspace trust (`$HOME/.claude.json`).

**Rationale**: `useradd -m` creates a home that only UID 1000 can write or, under
Debian's `HOME_MODE`, even traverse. A 1003 instance must create
`~/.claude.json`, browser profiles (`~/.config`, `~/.cache`, `~/.pki`), the X
authority file and the noVNC/x11vnc state. Mode `1777` is the `/tmp` rule: any
UID can create entries, none can delete another's. The home is per-container and
disposable (spec Edge Cases), so nothing durable depends on it.

**Alternatives considered**: a per-instance home under `/tmp` created by the
entrypoint — breaks the `--with-login` mount paths, which compose fixes before the
entrypoint runs. Rejected.

## R3. Other write paths in the release image

**Decision**: Inventory, with the change each needs:

| Path | Writer | Change |
|---|---|---|
| `/home/autonomous` | CLI config seed, trust, browsers, display, viewer | R2 (`1777`) |
| `/app/tmp` (`RELEASE_TMP` default) | release boot writes the runtime `sys.config` from `runtime.exs` | create at build, mode `1777` |
| `/tmp`, `/tmp/.X11-unix` | Xvfb, nss files (R1) | none (already `1777`) |
| `$AUTONOMOUS_REPO`, `$AUTONOMOUS_ROOT` | instance, worktrees, Mnesia, transcripts | none: bind mounts owned by the operator, container runs as the operator's numeric UID |
| User-declared volumes (041) | toolchains, caches | none: the wrapper already chowns mount roots to `AUTONOMOUS_UID:AUTONOMOUS_GID` every start |
| `/opt/ms-playwright` | read-only at runtime (`PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1`) | none |
| `/app` (rest, incl. `releases/COOKIE`) | read-only at runtime, but must be readable by any UID (the tree is `--chown=autonomous`, 1000) | `chmod -R a+rX /app` at build, so the release script can read `releases/COOKIE` and the boot files under any identity |

`toolchain`/`dev` paths (`/opt/mise`, `/opt/mix`, `/opt/hex`, `/build`,
`/workspace`) are not in a published image and stay owned by the build UID
(FR-012).

**Rationale**: FR-004 asks for every write location to be usable by any non-root
identity. The list is verified, not trusted: the CI runtime check (R8) boots the
release, launches the three browsers, the display and the viewer, and runs a
worktree cycle under a non-1000 identity, so a missed path fails before merge
(SC-005).

**Alternatives considered**: `ENV RELEASE_TMP=/tmp/...` — the release script
does not create the directory; a pre-created `1777` directory is one line and
keeps the default.

## R4. Engine sidecar under an arbitrary identity (Amendment 2026-11-09)

**Decision**: The `engine` stage adds `su-exec` (Alpine package) and
`scripts/engine-identity.sh` at `/usr/local/bin/engine-identity.sh`. Its default
`USER ${UID}` and entrypoint stay as today, so a local engine never runs the
script. `compose.published-engine.yaml` (added only with `--published --docker`)
sets on `engine`: `user: "0:0"`, `entrypoint: ["/usr/local/bin/engine-identity.sh"]`
and `AUTONOMOUS_ENGINE_UID` / `AUTONOMOUS_ENGINE_GID` from `AUTONOMOUS_UID` /
`AUTONOMOUS_GID`. The script, in order:

1. refuses a missing, non-numeric, `0` UID or `0` GID (exit 1, message names the
   identity);
2. when the `rootless` user's UID/GID differ from the requested pair, recreates
   it exactly as the build step does (reuse a group with the GID, else create
   one), with home `/home/rootless`;
3. ensures `rootless:100000:65536` in `/etc/subuid` and `/etc/subgid`;
4. creates `/run/user/<uid>` (mode `0700`, owned by the identity) and exports
   `XDG_RUNTIME_DIR` and `HOME=/home/rootless`;
5. chowns `/home/rootless`, `/home/rootless/.local`, `/home/rootless/.local/share`
   (non-recursive) and the storage mount root only when it is empty (R5);
6. `exec su-exec rootless dockerd-entrypoint.sh "$@"` — the compose `command`
   (`dockerd --host=unix:///run/user/<uid>/docker.sock --host=tcp://0.0.0.0:2375`)
   is unchanged.

**Rationale**: rootlesskit maps the namespace through the setuid `newuidmap`,
which calls `getpwuid` and exits (`Cannot determine your user name`) without an
account entry; it ignores `LD_PRELOAD`. Making `/etc/passwd` or `/etc/subuid`
writable for the daemon's UID would let a session (`docker run -v /etc:/x` on the
rootless engine, whose namespace root is that UID) rewrite the subordinate ranges
and map the sidecar's real root at the next start. A root prelude in the one
container that is already `privileged` (constitution III permits it) adds no path
from a session: sessions reach the engine only through the daemon, which starts
after the drop. The daemon still runs rootless as the operator's UID, so files a
session's containers write through bind mounts stay operator-owned.

**Alternatives considered**: pre-baked account and subordinate entries for a UID
range (bounded, not "any"; megabytes of entries); keeping the engine 1000-only
(narrows FR-007). Both offered to the operator; root prelude chosen.

## R5. Engine storage volume on first use

**Decision**: The prelude chowns the storage mount root
(`/home/rootless/.local/share/docker`) to the identity only when the directory is
empty. A non-empty volume is left as it is (FR-015); a daemon start failure on a
volume created under another identity surfaces in the sidecar log, and the
documentation names `reset-cache --engine` / `stop --purge`.

**Rationale**: Docker initialises a new named volume from the image directory,
which is owned by the build UID (1000). Without the first-use chown a 1003
operator's first `--docker` start fails on a fresh volume, which is not the
cross-identity reuse case the clarification excluded. Checking emptiness, not
ownership, keeps the rule mechanical.

**Alternatives considered**: mode `1777` on the image directory (dockerd's
data-root ends up world-writable); chowning on every start (that is the excluded
ownership correction).

## R6. Identity-support declaration

**Decision**: The bake `_published` target adds label
`dev.autonomous.identity=any` to every published image (release, engine, and the
CI-only dev image). `dev.autonomous.uid` / `dev.autonomous.gid` stay `1000`: they
now describe the baked default account, and a spec 049 wrapper keeps accepting a
new image on a 1000:1000 host.

**Rationale**: FR-010 needs a declaration the wrapper can read with one
`docker image inspect`; a label matches the existing uid/gid/variants labels and
needs no registry API.

**Alternatives considered**: changing the uid/gid labels to `any` (breaks spec
049 wrappers on 1000 hosts); a version comparison (sha and edge references carry
no comparable version).

## R7. Wrapper checks and exit codes

**Decision**: The published preflight becomes (full contract:
`contracts/wrapper-published.md`):

- step 4: host UID `0` or GID `0` → **80** `published images do not run as root;
  this host is <uid>:<gid>. Start as a non-root user`. No other identity is
  refused here;
- step 6, per pulled image: label `dev.autonomous.identity` = `any` → accept;
  label absent → spec 049 rule: host `1000:1000` and uid/gid labels `1000` →
  accept, otherwise **80** `published image <ref> predates any-identity support
  and runs only as 1000:1000; this host is <uid>:<gid>. Select a newer reference
  or build locally: scripts/autonomous build --release`.

Exit 80 now means "this host identity cannot run this published selection".
79, 81, 82 and the build-time-only refusals are unchanged (FR-011). The wrapper
already exports `AUTONOMOUS_UID`/`AUTONOMOUS_GID` and compose already sets
`user:` from them, so FR-002's "pass the identity" needs no new argument.

**Rationale**: Root must be refused before any docker call (FR-008, SC-006); the
declaration exists only after the pull, so the pre-feature check stays at step 6,
still before any container, network or volume.

**Alternatives considered**: a new exit code for root (83). Rejected: 80 already
means "identity mismatch" to operators and scripts; the message distinguishes the
cause, as FR-008 asks.

## R8. CI proof under a non-1000 identity

**Decision**: `scripts/ci/image-runtime-check.sh` gains kind `release-any`: the
release image under `AUTONOMOUS_CHECK_ANY_IDENTITY` (default `1003:1004` — UID and
GID differ and neither exists in the image, covering the edge case and both NSS
lookups). Every per-kind fixture is chowned to that kind's identity (sudo when
needed, as today). Two new subcommands, valid for every kind:

- `identity <kind>`: inside the container, `id -un`, `getent passwd "$(id -u)"`,
  `test -w "$HOME"`, `node -e 'os.userInfo()'`, `python3 -c 'getpass.getuser()'`,
  `ssh -G github.com` (no network: prints config), `git var GIT_COMMITTER_IDENT`;
- `worktree <kind>`: inside the container, `git worktree add -b ci/check` in the
  fixture repo under the state root, commit a file with an inline identity,
  `git worktree remove`; then on the host, `stat` the created branch ref and the
  instance record (`instance.json`) and require the kind's UID:GID (FR-003).

`ci.yml` starts `release` and `release-any` back to back and then runs
`entrypoint`, `browsers`, `display`, `viewer`, `identity`, `worktree` per kind, so
the two boots overlap. Each step name carries the kind and the failing line names
the identity (FR-013, SC-005). The forbidden list (no network, no credentials, no
`--privileged`) is unchanged and the guard test covers the new kind.

**Rationale**: SC-008 allows about 29 s on the warm check; a second sequential
release pass would cost roughly a minute (boot wait plus three browser launches).
Overlapping the boots leaves only the per-step execs sequential.

**Alternatives considered**: a separate job (doubles image load and runner
setup); checking only `entrypoint` under the alternate identity (FR-013 names
browsers, display and viewer too).

## R9. Byte-identical non-published path

**Decision**: No change to `compose.yaml`, `compose.engine.yaml` or any overlay
that a non-published start uses. Image changes (R1–R3: package, home mode,
`/app/tmp`; R4: package and an unused script) are inert when the account entry
exists, which is every local build. `container_published_cli_test` and the
existing `StubDocker` argv assertions prove FR-012/SC-007; new cases cover R7.

**Rationale**: FR-012 is about the operator surface (argv and output); image
contents may change if behaviour does not.

**Alternatives considered**: a build arg gating R1–R3 for published builds only —
two image shapes to test for no behavioural gain. Rejected.

## R10. Constitution and spec 049 amendments

**Decision**: No constitution wording assumes a single image identity (searched
Principles, Technology Stack, Quality sections). Principle III already allows the
privileged engine sidecar and requires only that the daemon run rootless, which
R4 keeps. No version bump. Spec 049's FR-025b, User Story 4 scenario 7, SC-008
host condition, the "UID/GID 1000 only" assumption and
`specs/049-ci-cd-pipeline/contracts/wrapper-published.md` get a superseded note
pointing here; `docs/container.md`, `docs/runbook.md`, the wrapper usage header
and `CLAUDE.md` describe the new rule (FR-017, FR-018).

## R11. Measuring SC-008

**Decision**: On the pull request, report `docker image inspect --format
'{{.Size}}' autonomous-release:ci` (MiB) and the duration of the `images` job on a
warm cache (re-run after a first green run, as spec 049 did), against 2998 MiB
and 9m35s. Expected size delta: `libnss-wrapper` (~100 KiB) only; `su-exec` is in
the engine image.
