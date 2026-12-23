# Implementation Plan: Manager environment in effect during its own steps

**Branch**: `073-manager-env-before-steps` | **Date**: 2026-12-20 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/073-manager-env-before-steps/spec.md`

## Summary

`scripts/target_image.py generate/4` emits a manager's `ENV <env>` and `ENV PATH="<path>:${PATH}"`
after its `install`/`run` steps, so a self-installing manager (`mise` into `/opt/mise/bin`) fails its
own `run` with exit 127 → build exit 84 on the minimal base. Fix: emit those two lines **before** the
manager's `install` loop, keep them uncounted/unprinted, and raise generator version `G` 1 → 2 so every
target rebuilds once (`building (changed: image recipe)`). Final image environment is provably unchanged
(research R2). Amend the 053 contract order, `docs/container.md`, runbook note, CLAUDE.md section; add
tests for the self-install case, env-scoped writes, final-env equality, and the tag change.

## Technical Context

**Language/Version**: Python >= 3.11 stdlib (`scripts/target_image.py`); Elixir 1.20.2-otp-28 for the ExUnit tests that drive it

**Primary Dependencies**: none new; Docker (BuildKit and legacy builder output parsing unchanged)

**Storage**: N/A — no store change (schema stays v14)

**Testing**: ExUnit (`test/autonomous/target_image_py_test.exs`, `StubDocker`), manual real build per quickstart, CI `images` job fixture build

**Target Platform**: Linux container images built on host/CI Docker

**Project Type**: CLI build script inside the orchestrator repo

**Performance Goals**: N/A (one extra rebuild per target after upgrade)

**Constraints**: final image env identical (FR-004); printed step lines and BuildKit ordinals unchanged (FR-008); build isolation (053 FR-008/009, 060 secrets) unchanged

**Scale/Scope**: one function (~10 lines moved), one constant, ~5 tests, 4 doc touch points

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Assessment |
|---|---|
| I. Pure core, isolated contracts | Pass — no `lib/` change; generator stays the single Dockerfile producer. |
| II. Fail loud at boundaries | Pass — exit 84 path unchanged; fixes a false failure. |
| III. Container-bounded execution | Pass — same declaration surface, same one-file rule, commands still run only inside the image build as root with `HOME=/opt/autonomous/home`, no new mount/secret/arg; registry prelude (limit 8) unchanged. |
| IV. Cost transparency; drain, don't kill | N/A. |
| V. Human-in-the-loop escalation | N/A. |
| VI. Idiomatic Elixir/OTP | N/A (tests only). |
| VII. Operator surfaces tell the truth | Pass — rebuild announced by existing `building (changed: image recipe)` line; docs updated to the real order. |
| Development Workflow | Pass — behaviour change delivered as a numbered Spec Kit feature with tests. |

No constitution amendment (research R7). Post-design re-check: unchanged, pass.

## Project Structure

### Documentation (this feature)

```text
specs/073-manager-env-before-steps/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   └── target-image-order.md
└── tasks.md              # /speckit-tasks
```

### Source Code (repository root)

```text
scripts/
└── target_image.py                         # generate/4: move manager ENV lines; G = 2
test/autonomous/
└── target_image_py_test.exs                # order test updated; new I1/I2/I3, generator 2, reuse tests
specs/053-target-image-build/contracts/
└── target-image.md                         # per-manager block amended (073 note)
docs/
├── container.md                            # "Layers" bullet order
└── runbook.md                              # one-time rebuild + workaround note
CLAUDE.md                                   # "Manager env before its steps (feature 073)" section
```

**Structure Decision**: Single-repo change confined to the target image generator, its tests and docs.
`init` (061 check 3) and the CI fixture build pick up the new order through `target_image.py ensure`
with no code of their own.

## Design notes

- Per manager: `env` (if non-empty) → `path` (if non-empty) → `install` → `COPY files` → `WORKDIR` → `run`.
- Tests that pin `"generator" => 1` (`target_image_py_test.exs` lines ~162, ~1374) move to `2`.
- Existing "full file follows the normative order" test moves the two `ENV` markers ahead of
  `curl -fsSL https://mise.run | sh`.
- New test fixtures: two managers + setup (final `ENV` sequence equality against the recorded pre-073
  sequence), a manager without `env`/`path`, a single self-installing manager (Dockerfile ordering; the
  real-build proof is quickstart §2 and the CI fixture, since the suite uses `StubDocker`).
- Real-build regression: consider extending `test/fixtures/ci_target/.autonomous.toml` so its manager's
  `run` calls `fixture-tool` by name after `install` places it — requires `files` copy before `run`,
  already true; adds `env` with a data dir checked by `image-runtime-check.sh manager`. Decide in tasks.

## Complexity Tracking

None.
