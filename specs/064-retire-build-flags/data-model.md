# Data model: Retire build flags (064)

No store change (Mnesia schema stays v11). No new file format. The "entities" are wrapper
state and image content; this page fixes their shape after the slice.

## Retired-flag refusal

| Field     | Value                                                                 |
|-----------|-----------------------------------------------------------------------|
| trigger   | one of `--web`, `--desktop`, `--android`, `--docker`, `--apt[=]<v>` on `build`/`shell`/`console`/`release` |
| collected | ordered, de-duplicated list of `(flag, key)` from argv                |
| keys      | `image.capabilities.web` · `.desktop` · `.android` · `.docker` · `image.apt` |
| exit      | 2                                                                     |
| when      | parse time, before any `docker` call; before the `--published` block  |
| effects   | none: no image, container, volume, network, file                      |

Companion: **Playwright variable refusal** — `build` only, `PLAYWRIGHT_VERSION` non-empty,
key `image.capabilities.web.playwright`, exit 2, after the flag refusal.

## Wrapper state (scripts/autonomous)

| Variable           | Before 064                          | After 064                               |
|--------------------|-------------------------------------|-----------------------------------------|
| `with_web`         | set by `--web`                      | removed                                 |
| `with_desktop`     | set by `--desktop`                  | removed                                 |
| `with_android`     | set by `--android`                  | removed                                 |
| `apt_packages`     | accumulated by `--apt` (`add_apt`)  | removed, with `add_apt`                 |
| `deferred_unknown` | `--apt` on start commands → 79/2    | removed                                 |
| `with_docker`      | `--docker` or file `docker = true`  | file `docker = true` only (`capabilities_apply`) |
| `engine_from_file` | file asked for the sidecar          | removed (equals `with_docker`)          |
| `retired`          | —                                   | new: keys of retired flags seen         |
| `cap_*`            | from target file                    | unchanged                               |

Engine decision (FR-010): `with_docker = 1 ⇔ cap_docker = 1`.

## Minimal local base

Same content as the minimal published base (057) apart from the UID/GID it was built for:

- present: OS base packages, Node, `gh`, agent CLI, `scripts/android-emulator`, ssh pins,
  `/etc/autonomous/base-apt-packages` + its packages;
- absent: browsers/Playwright, display stack, docker/compose/buildx, Android SDK/JDK,
  `/etc/autonomous/apt-packages`, `/etc/autonomous/container-engine`;
- ENV: no `PLAYWRIGHT_*`, `NODE_PATH`, `ANDROID_*`, no Android `PATH` dirs.

Details: `contracts/image-recipe.md`.

## Capability fixture file (smoke)

A `.autonomous.toml` written by a smoke function into its temporary target:

```toml
version = 1

[image.capabilities]
docker = true          # or: web = { playwright = "<pin>" } / desktop = true / android = true
```

Pins used in fixtures come from the same sources as `test/fixtures/ci_target/.autonomous.toml`
(Playwright: the CI fixture pin). Validation: `target_file.py check` must pass on each.

## Pin sources (FR-015a/b)

| Pin                      | Single source                         | Guard                               |
|--------------------------|---------------------------------------|-------------------------------------|
| Playwright               | target file `web.playwright` only     | CI fixture pin is exact X.Y.Z; Dockerfile has none |
| docker client            | `scripts/capabilities/docker.sh`      | equals Dockerfile `ARG DOCKER_VERSION` (FR-015b) |
| compose, buildx          | `scripts/capabilities/docker.sh`      | Dockerfile has none                 |
| Android tools            | `scripts/capabilities/android.sh`     | Dockerfile has none                 |
| engine base image        | Dockerfile global `ARG DOCKER_VERSION`| equals docker.sh (FR-015b)          |
