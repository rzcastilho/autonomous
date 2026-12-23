# Feature Specification: Manager environment in effect during its own steps

**Feature Branch**: `073-manager-env-before-steps`

**Created**: 2026-12-20

**Status**: Draft

**Input**: User description: "manager env/path in effect during its install/run steps. Context: scripts/target_image.py generate/4 (and the normative order in specs/053-target-image-build/contracts/target-image.md lines 34-40) emits a manager's `ENV <env>` and `ENV PATH="<path>:${PATH}"` only AFTER that manager's install and run steps. A manager that installs its own binary into a declared `path` dir (e.g. mise via `MISE_INSTALL_PATH=/opt/mise/bin/mise`) then fails `run = [\"mise install\"]` with `/bin/sh: 1: mise: not found` (exit 127, build exit 84), and declared env (MISE_DATA_DIR, RUSTUP_HOME, CARGO_HOME) is not in effect during install/run, so tools land in the build HOME instead of the declared dirs. Hidden until now because the pre-057 local base shipped mise; the minimal published base (edge) does not. Observed on target agentic-crypto-trader with `scripts/autonomous release --published edge`. Desired: a manager's env and path are in effect for its own install and run steps (and later managers/setup, as today); the change alters the generated Dockerfile and therefore the image hash, so every target with a manager env/path rebuilds once; contract 053 order amended."

## Context

A target declares toolchain managers in `.autonomous.toml` (`[[image.manager]]`: `name`, `install`,
`files`, `run`, `path`, `env`). The target image build (feature 053) runs each manager's `install`
commands, copies its `files`, runs its `run` commands, and only then applies the manager's `env`
variables and prepends its `path` directories. So the variables and directories a manager declares
apply to every later manager, to `setup` and to sessions, but **not to the manager's own `install` and
`run` commands**.

That order is wrong for the most common manager shape: an installer that puts the manager's binary in
a declared `path` directory, followed by a `run` command that calls the binary by name and relies on the
declared variables to choose where tools go. Observed on 2026-12-20 (target `agentic-crypto-trader`,
`release --published edge`): `install` put `mise` in `/opt/mise/bin`, `run = ["mise install"]` failed
with `/bin/sh: 1: mise: not found` (exit 127), and the start ended with build exit 84. Had the binary been
found, the declared `MISE_DATA_DIR`, `RUSTUP_HOME` and `CARGO_HOME` would still have been unset during
`run`, so the toolchains would have been installed under the build home instead of the declared
directories, and the declared shims directory would have stayed empty.

The defect was hidden because the pre-057 local base images shipped their own `mise` on `PATH`; the
minimal published base (057, and every local base since 064) does not. Today's workaround is to spell
out the binary's full path and every variable inline in each `run` command, duplicating `path` and `env`.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - A manager's own `run` commands find its binary and use its variables (Priority: P1)

An operator declares a manager whose `install` places a binary in one of the manager's `path` directories
and whose `run` command calls that binary by name, with `env` saying where tools must go. The operator
starts the target (`shell`, `console` or `release`, with or without `--published`). The image builds,
the `run` command finds the binary, and the tools land in the declared directories.

**Why this priority**: This is the failure that blocks a start today on every minimal base. Without it
the target file cannot describe a self-installed manager without duplicating its `path` and `env` inline.

**Independent Test**: Build a target image from a fixture file with one manager whose `install` writes an
executable into a `path` directory and whose `run` calls it by name and writes into a directory named by
an `env` variable; the build succeeds and the file exists at the declared location in the image.

**Acceptance Scenarios**:

1. **Given** a manager with `install` that writes `<dir>/tool`, `path = ["<dir>"]` and `run = ["tool …"]`,
   **When** the target image builds on a base that has no `tool`, **Then** the build succeeds (no exit 84).
2. **Given** a manager with `env = { DATA = "/opt/data" }` and a `run` command that writes under `$DATA`,
   **When** the image builds, **Then** the written files are under `/opt/data`, not under the build home.
3. **Given** a manager with `env` and `path`, **When** its `install` commands run, **Then** the declared
   variables and directories are already in effect for them as well.
4. **Given** the `agentic-crypto-trader` file before its workaround (`run = ["mise install"]`), **When** the
   operator starts it on the published `edge` base, **Then** the image builds and `mise` toolchains are
   installed under the declared `MISE_DATA_DIR`.

---

### User Story 2 - Later managers, setup and sessions see exactly what they see today (Priority: P2)

An operator with several managers and `setup` commands relies on each manager's `env` and `path` being in
effect for every later manager, for `setup`, and for sessions. After this change those later steps and
the session environment observe the same variables, the same `PATH` order and the same
`AUTONOMOUS_TARGET_PATH` as before.

**Why this priority**: Moving where a manager's settings take effect must not change what anything after
it observes; otherwise the fix trades one breakage for another.

**Independent Test**: For a fixture with two managers (both declaring `path` and `env`) plus `setup`,
compare the image's final environment (variables, `PATH`, `AUTONOMOUS_TARGET_PATH`) before and after the
change; they are equal.

**Acceptance Scenarios**:

1. **Given** two managers A then B, each with `path`, **When** the image builds, **Then** the final `PATH`
   order is B's directories, then A's, then the base's, as today.
2. **Given** managers with `env` and a `setup` command that reads those variables, **When** the image
   builds, **Then** `setup` sees the same values as today.
3. **Given** any target file, **When** a session starts, **Then** its launch `PATH` and inherited variables
   are unchanged from today.

---

### User Story 3 - Operators know the image rebuilds once and why (Priority: P3)

An operator whose target already has a built image starts the target after upgrading. The image rebuilds
once, and the start line says it is building; afterwards starts reuse the image as before. Targets whose
managers declare neither `env` nor `path` are treated the same way (one rebuild), because the generated
image shape changed.

**Why this priority**: A silent one-time rebuild is expected and harmless, but operators read the start
line to judge cost; it must be predictable and documented.

**Independent Test**: Build a fixture image with the previous release, upgrade, start again: exactly one
build, then reuse on the next start.

**Acceptance Scenarios**:

1. **Given** an image built before this change, **When** the operator starts the same target after
   upgrading, **Then** a new image is built once and the following start reuses it.
2. **Given** the operator reads the runbook/container docs, **When** looking up the layer order, **Then**
   the documented order shows a manager's `env` and `path` applied before its `install`.

---

### Edge Cases

- A manager declares `env` or `path` but no `install` and no `run` (only `files`): the variables and
  directories still take effect, at a point no later than today, and the final environment is unchanged.
- A manager declares neither `env` nor `path`: its steps run exactly as today.
- A `path` directory does not exist yet when `install` starts: the build must not fail for that reason
  alone (a missing `PATH` entry is harmless until the binary is created).
- A manager's `env` value changes the behaviour of its own installer (for example a variable the
  installer reads to pick its destination): this is now in effect during `install`, which is the intended
  behaviour; operators who relied on the old order are covered by the documented one-time behaviour change.
- A manager's `env` names a variable a capability sets: still refused at validation (feature 055),
  unchanged.
- The `permissions check` over each manager `path` entry still runs after `setup` and still passes or
  fails as today.
- A target with a workaround already in place (full binary path and inline variables in `run`): still
  builds; the inline values match the declared ones, so behaviour is the same.
- Private registry token prelude (feature 060) on manager steps: unchanged, still applied to every
  `install` and `run` step.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: A manager's declared `env` variables MUST be in effect for every one of that manager's own
  `install` and `run` commands.
- **FR-002**: A manager's declared `path` directories MUST be prepended to the command search path for
  every one of that manager's own `install` and `run` commands, in the declared order.
- **FR-003**: A manager's `env` and `path` MUST remain in effect, with the same values and the same search
  path order as today, for every later manager, for `setup`, for the closing checks and for the final
  image environment.
- **FR-004**: The final image environment (every variable, `PATH`, `AUTONOMOUS_TARGET_PATH`) MUST be equal to
  what the current generator produces for the same target file.
- **FR-005**: A manager with neither `env` nor `path` MUST produce the same steps, in the same relative
  order, as today.
- **FR-006**: The normative step order in the target image contract (feature 053) MUST be amended to place
  each manager's `env` and `path` before its `install` steps; the operator documentation describing the
  layer order MUST match.
- **FR-007**: Because the generated image shape changes, an image built before this change MUST NOT be
  reused: every target rebuilds once after the upgrade, and an unchanged target reuses the new image on the
  next start.
- **FR-008**: The printed build step labels (the `step` lines and the failure block naming the failing step)
  MUST keep their current wording for `install`, `run` and `setup` commands; setting a manager's `env` and
  `path` MUST NOT add a printed step.
- **FR-009**: Validation of `.autonomous.toml` (`check`), the declared-environment record and the session
  environment MUST be unchanged; the change is confined to how the image is built.
- **FR-010**: The init flow's proof that a generated file builds (feature 061 check 3) MUST use the new order,
  so a freshly generated file with a self-installing manager is proven against the behaviour it will get.
- **FR-011**: Automated tests MUST cover: a manager whose `run` calls a binary its `install` placed in a
  `path` directory; a manager whose `run` writes under a directory named by its `env`; unchanged final
  environment for a multi-manager fixture; and the image-tag change.

### Key Entities

- **Manager declaration**: one `[[image.manager]]` entry — name, install commands, files, run commands,
  path directories, environment variables. Its `path` and `env` now scope over its own commands too.
- **Target image contract**: the normative step order of the generated image (feature 053), amended here.
- **Image tag**: derived from the generator version, the base, the normalized `[image]` table and manager
  files; it changes for every target because the generator's output shape changes.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: The `agentic-crypto-trader` target file as originally generated (`run = ["mise install"]`)
  builds on the published minimal base with zero edits.
- **SC-002**: For 100% of existing fixture target files, the final image environment (variables and search
  path) is identical before and after the change.
- **SC-003**: After upgrading, each target rebuilds its image exactly once; the next start reuses it.
- **SC-004**: Target files no longer need to repeat a manager's `path` or `env` inside its `run` commands; the
  workaround can be removed from `agentic-crypto-trader` without the build failing.

## Assumptions

- The change applies to every base (local `dev`/`release` and published); the pre-057 local base that
  shipped `mise` is no longer supported, so no special case is kept for it.
- Applying a manager's `env` before its `install` (not only before `run`) is the intended behaviour: the
  declared variables describe where that manager lives, which its installer also needs.
- The generator version is the mechanism that forces the one-time rebuild; no store, run-record or
  console change is needed.
- The dev-shape risk documented today (the dev image's own `MISE_DATA_DIR`) is unchanged by this feature.
- No constitution change is expected: Principle III limits on what the target file may declare are
  untouched; only the build order within the existing declaration changes.
- Behaviour of the `agentic-crypto-trader` workaround (full path and inline variables) stays valid; removing
  it is the target owner's choice.
