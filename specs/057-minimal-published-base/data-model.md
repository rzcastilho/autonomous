# Data model: Minimal published base

No Mnesia or store change (schema stays v10). No file under `lib/` changes. The "entities" are
image contents, build-definition fields and CI steps.

## Minimal base (published release image)

Built from Dockerfile stage `release` with only `UID=1000`, `GID=1000` set.

| Category | Required state | Evidence (CI) |
|---|---|---|
| Orchestrator release `/app` | present | `start`, `entrypoint` |
| git, gh, claude, node, python3, ssh | present on `PATH` | `minimal` group `present` |
| `/etc/ssh/github_known_hosts` | present | `minimal` group `present` |
| Default packages (`scripts/apt/base-packages`) | installed, recorded at `/etc/autonomous/base-apt-packages` | `entrypoint`, `minimal` `present` |
| Account-identity support (`libnss_wrapper`, `1777` home) | present | `identity` (both identities) |
| Browsers, Playwright | absent | `minimal` `browsers` |
| Display stack (Xvfb, x11vnc, websockify) | absent | `minimal` `display` |
| Android SDK | absent | `minimal` `android` |
| Container client + plugins + record | absent | `minimal` `container-client` |
| `sudo`, agent-root drop-in | absent | `minimal` `sudo` |
| `mise` | absent | `minimal` `toolchain` |
| Capability variables (`PLAYWRIGHT_*`, `NODE_PATH`, `ANDROID_*`) | not set in image config | `minimal` `env` |

## Build definition (`docker-bake.hcl` `_published`)

| Field | Before | After |
|---|---|---|
| `args.UID`, `args.GID` | `"1000"` | `"1000"` (unchanged) |
| `args.WITH_WEB`, `WITH_DESKTOP`, `WITH_DOCKER` | `"1"` | absent |
| label `dev.autonomous.variants` | `web,desktop,docker` | absent |
| labels OCI, `dev.autonomous.uid|gid|identity` | set | unchanged |
| targets `dev`, `release`, `engine`; group `ci` | — | unchanged |

Validation (guard test): `args` keys are exactly `{UID, GID}`; the label key does not appear in
any non-comment line.

## Runtime-check step matrix (`.github/workflows/ci.yml`)

| Kind | Job | Steps |
|---|---|---|
| `dev` | `images` | prepare, start, entrypoint, identity, worktree, stop |
| `release` | `images` | start, entrypoint, **minimal**, identity, worktree, stop |
| `release-any` | `images` | start, entrypoint, **minimal**, identity, worktree, stop |
| `fixture` | `images` | build, start, entrypoint, browsers, display, viewer, manager, package, docker, stop |
| `release` | `publish` | start, entrypoint, **minimal**, stop |

Rule: `browsers`, `display`, `viewer` appear only with kind `fixture`. `minimal` appears only
with `release` or `release-any`.

## Published image set

| Image | Size reported in | Content change |
|---|---|---|
| `autonomous-release` | `### Published images` table (existing) | minimal base |
| `autonomous-engine` | same table | none (label set only) |
