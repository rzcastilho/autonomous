# Research: Minimal published base

All Technical Context items were resolved from the repository; no open NEEDS CLARIFICATION.

## R1. Build definition: drop the capability arguments and the variants label

**Decision**: In `docker-bake.hcl`, the shared `_published` target keeps only `UID = "1000"` and
`GID = "1000"` under `args`. `WITH_WEB`, `WITH_DESKTOP` and `WITH_DOCKER` are removed, and the
label `dev.autonomous.variants` is removed. The other labels (OCI keys, `dev.autonomous.uid|gid`,
`dev.autonomous.identity=any`) stay. The header comment is rewritten to say the published base is
minimal and capabilities come from a target's `.autonomous.toml`. The target names (`dev`,
`release`, `engine`) and the `ci` group stay.

**Rationale**: The Dockerfile defaults are `WITH_WEB=0`, `WITH_ANDROID=0`, `WITH_DESKTOP=0`,
`WITH_DOCKER=0`, `WITH_AGENT_ROOT=0`, `EXTRA_APT_PACKAGES=""`. With no argument set, the base chain
selects `cap-web-0`, skips the desktop and container-client blocks, selects `cap-android-0`, and
installs no `sudo`. This gives FR-002, FR-003 and FR-004 with zero Dockerfile change, which FR-013
requires. The release stage already excludes `mise` (`FROM base AS release`, not `toolchain`).

**Alternatives considered**:
- Set the three arguments to `"0"` explicitly. Rejected: FR-004 says no argument may vary
  published content, and an explicit `0` invites a later edit back to `1`. The guard test asserts
  absence, which is simpler to state.
- Keep the label with an empty value. Rejected in clarify (Q2): the only reader is the removed
  summary step.
- Rename `_published`. Rejected: churn with no reader benefit.

## R2. Runtime check `start`: the viewer variable only for the fixture kind

**Decision**: `scripts/ci/image-runtime-check.sh start` passes `-e AUTONOMOUS_DISPLAY_VIEWER=1`
only when the kind is `fixture`. For `dev`, `release` and `release-any` the variable is absent.

**Rationale**: `scripts/container-entrypoint.sh` (around line 552) dies with
`AUTONOMOUS_DISPLAY needs the desktop capability …` when that variable is set and `Xvfb` is
missing. Today `start` sets it for every kind. On the minimal base, `start`/`entrypoint` for
`dev`, `release` and `release-any` would fail. This is the one script change that the new base
forces; without it SC-002 fails on the first run.

**Alternatives considered**:
- Make the entrypoint skip the display quietly. Rejected: it would remove a loud refusal that
  protects operators (Principle II), and the entrypoint is not in scope.
- Keep the variable and expect `entrypoint` to fail. Rejected: contradicts FR-007.

## R3. New runtime-check step `minimal`

**Decision**: Add `minimal <kind>` to the runtime check, accepted only for `release` and
`release-any` (any other kind is a usage error, exit 2). It runs one `docker exec` script in the
running container and prints one line per check group, then exits 1 if any group failed:

| group | `ok` when |
|---|---|
| `browsers` | no `/opt/ms-playwright`, no `playwright`, `chromium`, `chromium-browser`, `google-chrome`, `firefox` on `PATH` |
| `container-client` | no `docker` on `PATH`, no `/usr/local/lib/docker/cli-plugins`, no `/etc/autonomous/container-engine` |
| `display` | no `Xvfb`, `x11vnc`, `websockify` on `PATH` |
| `android` | no `/opt/android`, no `sdkmanager`, `emulator` on `PATH` |
| `sudo` | no `sudo` on `PATH`, no `/etc/sudoers.d/autonomous-agent-root` |
| `toolchain` | no `mise` on `PATH`, no `/opt/mise` |
| `env` | none of `PLAYWRIGHT_BROWSERS_PATH`, `PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD`, `NODE_PATH`, `ANDROID_HOME`, `ANDROID_SDK_ROOT`, `ANDROID_AVD_HOME` is set in the container config |
| `present` | `git`, `gh`, `claude`, `node`, `python3`, `ssh` on `PATH`; `/etc/ssh/github_known_hosts` exists; `/etc/autonomous/base-apt-packages` exists |

The `env` group reads `docker inspect -f '{{range .Config.Env}}…'`, not the exec environment, so
it sees exactly what the image sets (FR-003). Line shape stays
`ok|FAIL minimal <kind> (<uid>:<gid>): <group> …`.

**Rationale**: FR-015 requires browser and container-client absence; the other groups cost one
line each in the same exec and make US1's independent test (FR-001, FR-002, FR-003) a CI fact
instead of a by-hand inspection. The `present` group reuses what `entrypoint` does not already
cover (default packages are already checked by `entrypoint`; the group only checks the record
file exists). `account-identity` support is proven by the existing `identity` step.

**Alternatives considered**:
- Two separate steps (`no-browsers`, `no-container-client`). Rejected: more workflow steps and
  guard entries for the same exec.
- Accept `dev` too. Rejected: `dev` keeps `mise` by design (spec Assumptions), so the
  `toolchain` group would always fail there.
- Accept `fixture`. Rejected: the fixture holds every capability by design.

## R4. Where "browsers, display, viewer only on the fixture" is enforced

**Decision**: In the workflow and its guard test only. The script keeps accepting any kind for
`browsers`, `display` and `viewer`.

**Rationale**: FR-013 keeps local `--web`/`--desktop` builds. A maintainer reproducing locally on
such an image may still run those steps. The contract that matters (FR-007, FR-014) is what CI
runs, and `ci_workflow_guard_test` asserts it.

**Alternatives considered**: refuse those steps for non-fixture kinds in the script. Rejected:
removes a local reproduction path for no CI benefit.

## R5. `publish` job runtime checks

**Decision**: In the `publish` job remove the `browsers`, `display` and `viewer` steps for
`release`, and add `Runtime check release - minimal` after `entrypoint`. `start`, `entrypoint`
and the always-run `stop` stay.

**Rationale**: FR-007 forbids those steps on `release` anywhere in CI. The `minimal` step there
checks the exact image that is pushed (SC-001, SC-007), at the cost of one exec.

**Alternatives considered**: no `minimal` in `publish`. Rejected: `images` and `publish` build
separately; only the second one produces what is pushed.

## R6. Publish summary

**Decision**: Delete the workflow step `Report published and local-only variants`. Change nothing
in `scripts/ci/publish-images.sh`: its `### Published images` table already has one row per
pushed reference with a `size` column for `autonomous-release` and `autonomous-engine`.

**Rationale**: Clarify Q3. US4 is already met by the table; the deleted step was the only text
naming `web, desktop, docker` (SC-007).

## R7. Engine sidecar content

**Decision**: No change. The `engine` stage starts `FROM docker:${DOCKER_VERSION}-dind-rootless`
and reads only `UID`/`GID`, so removing the three arguments changes none of its layers. Only its
label set loses `dev.autonomous.variants` (FR-005 covers every CI image).

## R8. `--published --docker` without `docker = true`

**Finding**: For `shell|console|release`, `engine_preconditions` probes the target image
(`run_image` = target image tag) for a docker client. On a minimal published base with
`--docker` but no `docker = true` in the file, the start stops with exit 5 and the hint
`run scripts/autonomous build --docker`, which does not apply to a published base.

**Decision**: No wrapper change in this slice (FR-013). The published-image documentation says
that a target which needs the engine declares `docker = true`, which both builds the client in
and starts the sidecar (feature 055). The refusal is loud and nothing starts, so no silent
failure exists. A wording fix for the hint is a candidate follow-up.

**Alternatives considered**: make `--docker` imply the `docker` capability for published starts.
Rejected: changes wrapper behaviour and the plan hash, out of scope.

## R9. `dev` image

**Decision**: `dev` inherits the same two arguments, so it carries no browser, display or
container client either (clarify Q1). The `images` job keeps `prepare`, `start`, `entrypoint`,
`identity`, `worktree` and `stop` for `dev`, and drops `browsers`, `display` and `viewer`. `dev`
does not run `minimal` (R3).

## R10. CI duration and cache

**Finding**: The local layer cache (`/tmp/buildx-cache/<target>`) is keyed per target. Changing
the arguments invalidates the base layers once. The `dev` and `release` builds get shorter (no
Playwright download, no desktop packages, no static docker). The fixture build (spec 056, no
cache, `default` builder) now installs the web, desktop and docker recipes on top of a base that
holds none of them, so it does more work than before.

**Decision**: Accept. `images` keeps `timeout-minutes: 60`; the PR records the measured job
duration, as spec 056 did.

## R11. Documentation

**Decision**:
- `docs/container.md` *Published images (049)*: replace the *One flavor* and *Local-only
  variants* bullets with a *Minimal base* bullet (what is in it, what is not) and a *Migration*
  bullet (declare `web`, `desktop` or `docker` under `[image.capabilities]` in `.autonomous.toml`;
  every capability, system package and toolchain is available on a published base through that
  file; `--viewer` needs `desktop = true`; the engine needs `docker = true`).
- `docs/runbook.md` *Cut a release* step 3: the summary shows references and image sizes; no
  variant list.
- `CLAUDE.md`: one feature-057 paragraph.

`docs/runbook.md` line 1461 uses "variants" in an unrelated sense and stays.
