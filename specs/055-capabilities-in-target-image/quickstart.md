# Quickstart: validating capabilities in the target image

## Prerequisites

- Linux host, Docker Engine with BuildKit, Compose ≥ 2.24.4, `python3` ≥ 3.11.
- `mise trust mise.toml` done once. A **base built without capability flags**:
  `scripts/autonomous build`. This is the base the absence checks use (FR-007a).
- A scratch target repository `$T` with a committed `.autonomous.toml` (`version = 1`), a
  push remote and Spec Kit skills (feature 052 preflight).

## 1. Hermetic suite (no engine needed)

```bash
mise exec -- mix test test/autonomous/target_file_py_test.exs \
  test/autonomous/target_image_py_test.exs \
  test/autonomous/capability_recipes_test.exs \
  test/autonomous/container_capabilities_cli_test.exs \
  test/autonomous/volumes_py_test.exs \
  test/autonomous/declared_environment_test.exs \
  test/autonomous/web/config_live_declared_env_test.exs \
  test/autonomous/ci_bake_guard_test.exs
mise exec -- mix test     # full suite stays green, warnings as errors
```

Expected: schema table (FR-001–FR-004, SC-007), equal tags with no table and with an
all-`false` table (SC-004), a recipe edit changes only the tags of targets that use it
(SC-005), `--viewer` refusal with zero docker side effects (SC-003), flag plus file gives
one sidecar (FR-016).

## 2. Real engine: `scripts/container-smoke.sh capabilities`

The smoke subcommand runs the scenarios below against `$T` and prints one PASS/FAIL row
each. To run a scenario by hand:

| # | `.autonomous.toml` `[image.capabilities]` | Command | Expected |
|---|---|---|---|
| a | (none) | `scripts/autonomous shell --target $T` then `env \| grep -E 'PLAYWRIGHT\|ANDROID\|NODE_PATH'`, `ls /opt/ms-playwright` | no output, no directory; tag equals the pre-055 tag (SC-001, SC-004, SC-006) |
| b | `web = { playwright = "1.49.1" }` | start, then in a session `node -e` launching chromium, firefox and webkit with `require('playwright')` | 3/3 launch, `playwright --version` = 1.49.1 (SC-001) |
| c | `web = { playwright = "^1.49" }` and `gpu = true` | start | exit 2, two lines naming `image.capabilities.web.playwright` and `image.capabilities.gpu` (SC-007) |
| d | `docker = true` | `scripts/autonomous console --target $T` with no flag; in a session `docker run --rm hello-world` | sidecar ready, the container runs (SC-002). With `autonomous-engine:local` removed first, the start prints `image    autonomous-engine:local building` (FR-014a) |
| e | `docker = false` | start | `docker ps --filter label=com.docker.compose.service=engine` is empty (SC-002) |
| f | `docker = true`, plus `--docker` | start | one engine container (FR-016) |
| g | (no desktop) | `scripts/autonomous console --target $T --viewer` | exit 2 naming `image.capabilities.desktop`; no new container, network, volume or `autonomous-target-*` image (SC-003) |
| h | `desktop = true` | `console --viewer`, then `scripts/autonomous viewer --target $T` | the noVNC URL answers (FR-019) |
| i | `android = true` | start on a KVM host; `ls -l /dev/kvm` in the container; `android-emulator` boots | device present (FR-017). Off: no `/dev/kvm` in the container |
| j | `web = …` | build once, edit `scripts/capabilities/web.sh` (a comment), start | `building (changed: capabilities)`. With `android.sh` edited instead: `reused` (SC-005) |

## 3. Console

Start with `web = { playwright = "1.49.1" }` and `docker = true`, then open
`/config`. The declared-environment group shows `capabilities: web playwright 1.49.1`
and `docker`, and does not show desktop or android. With no capability, it shows
`no capabilities declared` (US6).

## Cleanup

`scripts/autonomous stop --target $T --purge` removes the target images, as in 053. The
engine image `autonomous-engine:local` is shared and is not removed by `stop`.
