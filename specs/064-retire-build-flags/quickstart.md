# Quickstart: validate 064 (retire build flags)

Prerequisites: Docker Engine + Compose ≥ 2.24.4 on Linux, `mise trust mise.toml` done, a
throwaway git target with a remote (any repo used for earlier smoke runs).

## 1. Hermetic suite (no docker)

```bash
mise exec -- mix test
```

Expected: green. The focused files are `container_build_options_test`,
`container_published_cli_test`, `container_engine_cli_test`, `container_capabilities_cli_test`,
`capability_recipes_test`, `ci_fixture_guard_test`, `ci_bake_guard_test`,
`base_apt_packages_guard_test` (see `contracts/`).

## 2. Refusals (US1, SC-001) — real wrapper, no stub

```bash
docker ps -aq | sort > /tmp/before; docker images -q | sort >> /tmp/before
for args in "build --web" "build --desktop" "build --android" "build --apt libpq-dev" \
            "build --apt=libpq-dev" "build --docker" "shell --target $T --docker" \
            "console --target $T --docker" "release --target $T --docker" \
            "release --target $T --published edge --android" \
            "release --target $T --published edge --apt x" \
            "build --web --apt x --docker"; do
  scripts/autonomous $args; echo "exit=$?"
done
PLAYWRIGHT_VERSION=1.49.1 scripts/autonomous build; echo "exit=$?"
docker ps -aq | sort > /tmp/after; docker images -q | sort >> /tmp/after; diff /tmp/before /tmp/after
```

Expected: every line `exit=2`; each message names the right key(s) per
`contracts/wrapper-retired-flags.md`; the last line names every flag; `diff` is empty.
`scripts/autonomous stop --target $T --web` → `unknown option '--web'`, exit 2.

Or: `scripts/container-smoke.sh retired-flags`.

## 3. Minimal local base (US2, SC-002)

```bash
scripts/autonomous build --release
for img in autonomous-dev:local autonomous-release:local; do
  docker run --rm --entrypoint sh $img -c '
    for b in docker playwright Xvfb adb sdkmanager java; do command -v $b && echo "FOUND $b"; done
    env | grep -E "^(PLAYWRIGHT_|NODE_PATH|ANDROID_)" && echo FOUND-ENV
    test -f /etc/autonomous/base-apt-packages && echo base-record-ok
    test -e /etc/autonomous/apt-packages && echo FOUND-extra-record
    test -e /etc/autonomous/container-engine && echo FOUND-engine-record
    true'
done
docker image inspect autonomous-engine:local >/dev/null 2>&1 && echo "engine image present (from an earlier build or start)"
```

Expected: only `base-record-ok` per image. `build` output lists no `engine` service.

## 4. File-driven capabilities and sidecar (US3, SC-003)

```bash
scripts/container-smoke.sh engine        # fixture with docker = true; step 14: file without docker
scripts/container-smoke.sh capabilities  # web/desktop/android/docker from fixture files
```

Expected: pass. With `docker = true` the start prints the engine line and
`docker info` works inside; without it no `engine` container exists and `DOCKER_HOST` is
unset. Removing `autonomous-engine:local` first shows the start building it on demand.

Published path (non-1000 host identity, a published ref carrying the engine image):
`scripts/container-smoke.sh published-identity` — its step 1 now starts from a fixture with
`docker = true`, no flag.

## 5. Other smoke hooks touched

```bash
scripts/container-smoke.sh sysdeps     # base-apt-packages only; no extra-package record check
scripts/container-smoke.sh us5         # web/desktop via a fixture file (target image), not build args
scripts/container-smoke.sh us6         # android via a fixture file (KVM or host-adb fallback)
```

## 6. Documentation sweep (US4, SC-004)

```bash
grep -nE -- '--(web|desktop|android|apt|docker)\b|PLAYWRIGHT_VERSION' \
  docs/container.md docs/runbook.md docs/enforcement.md README.md QUICKSTART.md CLAUDE.md .env.example
```

Expected: every hit is inside a "Retired (feature 064)" note that names the file key.

## 7. Constitution

`.specify/memory/constitution.md` reads 17.0.0; Principle III names only `docker = true` as the
way to create the sidecar; Principle II's retired-settings list includes build-time capability
and package options; a Sync Impact Report is prepended.
