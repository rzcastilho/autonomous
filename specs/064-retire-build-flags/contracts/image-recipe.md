# Contract: base image recipe after 064

Surface: `Dockerfile`, `compose.yaml` build args, `docker-bake.hcl`, `scripts/apt/base-packages`.

## Stages

| Stage       | From                                   | Change in 064                                   |
|-------------|----------------------------------------|-------------------------------------------------|
| `base`      | `debian:${DEBIAN_TAG}`                 | `base-pre` folded in; capability stages removed |
| `toolchain` | `base`                                 | unchanged                                        |
| `dev`       | `toolchain`                            | unchanged                                        |
| `build`     | `toolchain`                            | unchanged                                        |
| `release`   | `base`                                 | unchanged                                        |
| `engine`    | `docker:${DOCKER_VERSION}-dind-rootless` | unchanged                                      |

Removed stages: `base-pre`, `cap-web-0`, `cap-web-1`, `desktop-stage`, `cap-android-0`,
`cap-android-1`.

## ARGs

- Global: `DEBIAN_TAG`, `DOCKER_VERSION=<pin>` (engine stage only). Removed: `WITH_WEB`,
  `WITH_ANDROID`.
- `base`: `UID`, `GID`, `GH_VERSION`, `NODE_MAJOR`, `CLAUDE_CODE_VERSION`. Removed:
  `WITH_DESKTOP`, `PLAYWRIGHT_VERSION`, `ANDROID_CMDLINE_TOOLS`, `ANDROID_SYSTEM_IMAGE`,
  `ANDROID_PLATFORM`, `EXTRA_APT_PACKAGES`, `WITH_DOCKER`, re-declared `DOCKER_VERSION`,
  `COMPOSE_VERSION`, `BUILDX_VERSION`.

Invariant (guard, FR-015a): no ARG named `PLAYWRIGHT_VERSION`, `COMPOSE_VERSION`,
`BUILDX_VERSION`, `ANDROID_*`, `WITH_*`, `EXTRA_APT_PACKAGES` anywhere in the Dockerfile; exactly
one `ARG DOCKER_VERSION=`, before the first `FROM`.

Invariant (guard, FR-015b): `ARG DOCKER_VERSION=<v>` in the Dockerfile and `DOCKER_VERSION=<v>`
in `scripts/capabilities/docker.sh` are the same `<v>`.

## ENV in `base`

Only `DEBIAN_FRONTEND`, `AUTONOMOUS_CONTAINER`, `AUTONOMOUS_CONSOLE_IP`, `LANG`. No
`PLAYWRIGHT_*`, `NODE_PATH`, `ANDROID_*`, no Android `PATH` suffix (FR-006, FR-009).

## Content of `base`

Kept: OS packages, Node, `gh`, agent CLI, user, `safe.directory`, `scripts/android-emulator`
copy, GitHub ssh known hosts/config, `/etc/autonomous` (0755) with `base-apt-packages` and its
install. Removed: extra-package install and `/etc/autonomous/apt-packages`; docker client,
compose, buildx and `/etc/autonomous/container-engine` (the docker recipe writes that record in
a target image, unchanged).

## `compose.yaml`

`dev.build.args` and `release.build.args` keep `UID`/`GID` (and whatever else is not a removed
name); they lose `WITH_WEB`, `WITH_DESKTOP`, `WITH_ANDROID`, `EXTRA_APT_PACKAGES`,
`WITH_DOCKER`, `PLAYWRIGHT_VERSION`. Invariant: `compose.yaml` interpolates none of those names.

## `docker-bake.hcl`

Targets unchanged. The "never set" comment names only `DOCKER_VERSION` (the others no longer
exist). Guard: bake sets none of the removed names.

## `scripts/apt/base-packages`

Package list unchanged. Header comment: the per-target place for extra packages is
`image.apt` in `.autonomous.toml` (no mention of `--apt` except as retired).
