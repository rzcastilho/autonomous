# Implementation Plan: Retire build flags

**Branch**: `064-retire-build-flags` | **Date**: 2026-11-27 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/064-retire-build-flags/spec.md`

## Summary

Delete the second, per-operator way of shaping images. `scripts/autonomous` refuses `--web`,
`--desktop`, `--android`, `--docker` and `--apt` on `build|shell|console|release` (exit 2, at
parse time, naming every file key at once), and `build` refuses a non-empty `PLAYWRIGHT_VERSION`.
The exit-79 build-only rule under `--published` goes. The `Dockerfile` base loses its capability
stages, extra-package block and docker-client block (`base-pre` folds back into `base`); only the
global `DOCKER_VERSION` stays, for the `engine` stage. `build` builds `dev` (and `release`) only;
the engine image is built on demand by a start whose file says `docker = true` (feature 055 path,
now the only one). Guards move pin parity onto the recipes, smoke checks get capabilities from
fixture files, operator docs and Principle III are rewritten. No `lib/` behaviour, no store change.

**What this replaces (simplicity)**: five flags, one shell variable, six Dockerfile stages, two
`RUN` blocks, ~10 ARGs, six compose build args, the `deferred_unknown`/exit-79 rule and the
`engine_from_file` special case are removed; the only addition is one `retired` list in the parse
loop and its message. Net code goes down.

## Technical Context

**Language/Version**: POSIX `sh` (wrapper, entrypoint, smoke), Dockerfile (BuildKit syntax 1),
Compose v2 YAML, Python ≥ 3.11 stdlib (`scripts/*.py`, comment-only touch), Elixir 1.20.2-otp-28
(tests + three doc strings).

**Primary Dependencies**: Docker Engine + Compose ≥ 2.24.4 (unchanged); ExUnit with
`test/support/stub_docker.ex` for hermetic CLI tests.

**Storage**: N/A (Mnesia schema stays v11; no file format change).

**Testing**: `mise exec -- mix test` (hermetic guards + CLI tests through `StubDocker`);
`scripts/container-smoke.sh <hook>` by hand for live checks.

**Target Platform**: Linux host running the container runtime; CI `images` job.

**Project Type**: CLI wrapper + container image recipe of an Elixir/OTP service.

**Performance Goals**: N/A. Side effect: the local base builds faster (no capability stages).

**Constraints**: refusals before any `docker` call (FR-002); runs without a removed flag
byte-identical in wrapper output and container argv (SC-006); recipe scripts byte-identical
(FR-015, research R8).

**Scale/Scope**: ~1 wrapper, 1 Dockerfile, 6 compose files (comments/args), 1 bake comment,
entrypoint + `android-emulator` messages, smoke script (us5, us6, sysdeps, engine,
published-identity, capabilities, new retired-flags), ~12 test files, 6 docs + `.env.example`,
constitution.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Note |
|-----------|--------|------|
| I. Pure core, isolated contracts | PASS | No `lib/` logic touched; three doc strings reworded. |
| II. Fail loud at boundaries — retired settings | PASS | The whole slice is this rule: each retired flag and the Playwright variable refused on every surface that supplied it, nothing accepted and ignored. Amendment adds "a build-time capability or package option" to the named list (R13). |
| III. Container-bounded execution | **AMEND** | Text names "the explicit `--docker` option" as a way to create the privileged sidecar. After this slice that path is refused, so the text must change: sidecar only through `docker = true`. Limits (5)–(8) unchanged; agent container gains nothing. MAJOR → 17.0.0 (R13, FR-016). |
| IV. Cost / drain | N/A | |
| V. Human-in-the-loop | N/A | |
| VI. Idiomatic Elixir/OTP | N/A | No Elixir code paths. |
| VII. Operator surfaces tell the truth | PASS | Usage text, exit-code tables, entrypoint/engine messages, docs and the Configuration engine row doc strings stop pointing at removed flags (FR-008a, FR-012/013). |
| Quality & Test Discipline | PASS | Hermetic CLI tests via `StubDocker`; live checks stay in opt-in smoke. `warnings_as_errors` unaffected. |
| Technology Stack | PASS | No dependency added. |

Post-design re-check: PASS (same table; the design adds no surface beyond the refusal).

## Project Structure

### Documentation (this feature)

```text
specs/064-retire-build-flags/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── wrapper-retired-flags.md
│   └── image-recipe.md
├── checklists/requirements.md
└── tasks.md              # /speckit-tasks
```

### Source Code (repository root)

```text
scripts/
├── autonomous                     # parse-loop refusal, Playwright refusal, drop exit-79 rule,
│                                  # build = dev [+release], with_docker from file only,
│                                  # engine messages, usage + header text
├── container-entrypoint.sh        # two messages name image.capabilities.docker / .desktop
├── android-emulator               # two hint messages name image.capabilities.android
├── apt/base-packages              # header comment only (list unchanged)
├── capabilities.py                # comment only ("order of the base blocks" → registry order)
├── capabilities/*.sh              # UNCHANGED (hash input, R8)
└── container-smoke.sh             # us5/us6 via fixture files; sysdeps drops apt-packages;
                                   # engine + published-identity + capabilities f via file;
                                   # new retired-flags hook
Dockerfile                         # fold base-pre into base; remove cap stages, extra-apt and
                                   # docker-client blocks, capability ARGs; keep DOCKER_VERSION
compose.yaml                       # drop six build args
compose.engine.yaml, compose.engine-viewer.yaml, compose.published-engine.yaml,
compose.android.yaml, compose.desktop-viewer.yaml   # header comments
docker-bake.hcl                    # "never set" comment
lib/autonomous/container_engine.ex, lib/autonomous/web/container_engine_view.ex,
lib/autonomous/web/live/config_live.ex              # doc strings / comment only
test/autonomous/
├── container_build_options_test.exs     # --apt tests → refusal tests for all five flags,
│                                        # forms, commands, --published, combined, unknown-after
├── container_published_cli_test.exs     # exit-79 build-only cases → exit-2 refusal
├── container_engine_cli_test.exs        # --docker starts → file docker = true; build no engine
├── container_capabilities_cli_test.exs  # flag+file combos → refusal
├── container_target_file_cli_test.exs, container_target_image_cli_test.exs  # flag uses
├── container_engine_step_test.exs       # message text
├── capability_recipes_test.exs          # FR-015a/b guards
├── ci_fixture_guard_test.exs            # Playwright pin guard (R9)
├── ci_bake_guard_test.exs               # removed names stay unset
├── base_apt_packages_guard_test.exs     # grammar from target_file.py; base stage after fold;
│                                        # no extra-package block/record
└── (new) retired_build_flags_guard_test.exs  # Dockerfile/compose carry no removed name; base
                                              # ENV has no capability variable (US2 sc. 4)
test/support/stub_docker.ex              # drop WITH_* env capture if no longer needed
docs/container.md, docs/runbook.md, docs/enforcement.md, README.md, QUICKSTART.md, CLAUDE.md,
.env.example                             # file as the only place; retired notes
.specify/memory/constitution.md          # 17.0.0 (Principles II, III) + Sync Impact Report
```

**Structure Decision**: single repository, existing layout; no new module. One new guard test
file keeps the US2 recipe invariants in one place instead of spreading them across the 057 and
055 guards.

## Implementation notes

1. **Wrapper first, tests with it** (US1): add the `retired` collection + message, Playwright
   check, delete `add_apt`, `with_web|desktop|android`, `apt_packages`, `deferred_unknown`, the
   79 branches, the top-level `--docker` compose check and `--android` kvm call,
   `engine_from_file`; rewrite `build`; rewrite usage/header. Update CLI tests in the same step.
2. **Image** (US2): Dockerfile fold + deletions, `compose.yaml` args, bake comment, guards
   (`capability_recipes_test`, `ci_fixture_guard_test`, `ci_bake_guard_test`,
   `base_apt_packages_guard_test`, new `retired_build_flags_guard_test`).
3. **File-only sidecar** (US3): already wired by 055; verify `container_engine_cli_test` with
   `docker = true` fixtures covers local (on-demand build) and published (pull) paths, and that a
   start without it has no engine argv.
4. **Messages**: entrypoint, `android-emulator`, compose headers, `lib/` doc strings.
5. **Smoke** (US5): fixture-file rewrite + `retired-flags` hook.
6. **Docs + constitution** (US4): rewrite, then the doc grep in `quickstart.md` §6.

Ordering constraint: steps 1 and 2 touch disjoint files and can proceed in parallel; 5 depends on
1–2; 6 last so it describes the shipped behaviour.

## Risks

- **Operators with flag-built local images** lose capabilities on the next `build`. Mitigation:
  the refusal names the key; release note in `docs/runbook.md`.
- **Stale recipe comments** ("Installs what `build --web` does") stay on purpose (R8). Accepted;
  recorded here so analyze/review does not "fix" them.
- **Playwright parity guard narrows** (R9): no second Playwright value exists to compare with.
  Accepted by design.

## Complexity Tracking

No principle violation to justify. The Principle III text change is an amendment (R13), not a
deviation.
