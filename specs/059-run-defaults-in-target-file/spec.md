# Feature Specification: Run defaults in the target file

**Feature Branch**: `059-run-defaults-in-target-file` (stacked on `058-volumes-in-target-file`)

**Created**: 2026-11-24

**Status**: Draft

**Input**: User description: "@specs/autonomous/breakdown/003-target-settings/002-run-defaults-in-target-file.md, stack the branch over the current one" — run settings that are properties of a target, not of one run, are declared once in the target's `.autonomous.toml` and apply to every run of that target without being retyped.

## Clarifications

### Session 2026-11-24

- Q: When an operator edits `[run]` while the container is already running, when does the edit take effect? → A: The wrapper validates the file and hands the orchestrator a snapshot at `shell|console|release` start; an edit takes effect only after the container restarts.
- Q: Should Run Detail show each setting's original source (run option, file, default at capture), even after the run ends or is continued? → A: Yes. The run record stores the source of each captured setting next to its value (store schema v10 → v11); on continue, only values taken from the record show `recorded`; records written before this change, which carry no source, show `recorded`.
- Q: Should per-phase models and limits, which a run does not record today, be recorded so a continued parked run keeps them? → A: No. They stay unrecorded; on resume and continue they resolve from a live model edit (models only), then the file snapshot, then the default; neither has a run option.
- Q: What does the orchestrator do at boot if the `[run]` snapshot it receives is invalid (host and orchestrator rules drifted, or the data is corrupt)? → A: It decodes the snapshot strictly and refuses to boot, naming the offending key; a guard test proves the host rules and the orchestrator's run-option rules accept and reject the same values.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Declare a target's run defaults once (Priority: P1)

An operator adds `[run]` tables to the target's `.autonomous.toml`: the stack statements for plan and tasks, a model alias for any routed phase, the auto-remediation settings, the interactive-clarify settings and the phase limits. Every run of that target then uses those values with no option typed at start. Today these defaults live in the orchestrator's own configuration, sized from particular targets, or in the orchestrator's `.env`.

**Why this priority**: This is the point of the slice. A default that belongs to the target should travel with the target's tracked file, so every operator starts the same way and no private setting has to be copied between machines.

**Independent Test**: Set `run.models.implement = "opus"` in a target file, start a run with no model option, and check that implement sessions use that alias and that the Configuration page shows the source of that value as the file.

**Acceptance Scenarios**:

1. **Given** a file that sets `run.models.implement = "opus"`, **When** a run starts with no model option, **Then** implement sessions use `opus` and the Configuration page shows the value with source `file`.
2. **Given** a file that sets `run.plan_stack`, **When** a run starts with no stack option, **Then** the plan and tasks phases receive those stack statements.
3. **Given** a file with `run.analyze`, `run.clarify` and `run.limits` values, **When** a run starts with no matching option, **Then** each value governs its behavior and is shown with source `file`.
4. **Given** a file with no `[run]` table, **When** a run starts, **Then** every setting resolves exactly as it does today and each is shown with source `default`.

---

### User Story 2 - Precedence stays predictable (Priority: P1)

An operator starts, resumes or continues runs while the file, earlier recorded values and explicit options all exist. Each setting resolves in one fixed order (FR-005): for recorded settings, explicit run option, then on resume or continue the recorded value, then the file, then the default; models and limits have no option or record layer.

**Why this priority**: A new source of values is only safe if it never overrides something a person chose deliberately or something a parked run already committed to. A silent change of a parked run's threshold would alter what the run does without anyone deciding it.

**Independent Test**: Start a run with an explicit threshold option while the file sets a different threshold and check the option wins. Park a run that recorded threshold `high`, change the file to `critical`, continue the run, and check it keeps `high`.

**Acceptance Scenarios**:

1. **Given** the file sets a threshold and a run starts with an explicit threshold option, **When** the setting resolves, **Then** the option wins and the source is `run option`.
2. **Given** a parked run recorded threshold `high` and the file now says `critical`, **When** the operator continues the run, **Then** the run keeps `high` and the source is `recorded`.
3. **Given** a run that recorded no value for a setting and the file sets it, **When** the run is resumed or continued, **Then** the file's value applies and the source is `file`.
4. **Given** a model was edited on the Configuration page, **When** the next session of any run in that container starts, **Then** the edited model wins over the file for the life of that container.

---

### User Story 3 - An invalid value refuses the start (Priority: P1)

An operator writes a `[run]` value that its run option would reject: an unknown phase under `run.models`, a threshold that is not a severity, a timeout that is not a positive number. The start is refused on the host before anything is built or created, and the message names each offending key.

**Why this priority**: Today a bad value fails at the phase that would use it, possibly hours into a run. Validating the file at start moves that failure to the moment the operator can still fix it for free.

**Independent Test**: Set an unknown phase under `run.models`, start, and check the start is refused naming that key with nothing built, created or recorded.

**Acceptance Scenarios**:

1. **Given** the file sets an unknown phase under `run.models`, **When** the target starts, **Then** the start is refused, the message names the key, and no image, container, network, volume or run record is created.
2. **Given** several invalid `[run]` values at once, **When** the target starts, **Then** every violation is reported together, each naming its key, in the one block the file's other violations use.
3. **Given** a value that its run option would accept, **When** it appears in the file, **Then** the file accepts it; given a value its run option would reject, the file rejects it.
4. **Given** the file declares `pr_base` or `pr_remote`, **When** the file is validated, **Then** the key is a violation naming it as unknown.

---

### User Story 4 - See where each setting came from (Priority: P2)

An operator opens the Configuration page or a Run Detail page and sees, for each of these settings, its effective value and where it came from: run option, recorded, file or default.

**Why this priority**: With four possible sources, an effective value alone is not enough to understand a run. The source tells the operator whether to edit the file, retype an option or accept a recorded commitment.

**Independent Test**: Start runs that resolve the same setting from each of the four sources and check the Configuration page and Run Detail show the matching source label for each. Run Detail covers the recorded settings only.

**Acceptance Scenarios**:

1. **Given** a running or finished run, **When** the operator opens Run Detail, **Then** each setting the run records shows its value and its source; models and limits, which a run does not record, are not shown.
2. **Given** the Configuration page, **When** it renders, **Then** each of these settings shows the value a run started now would use and its source.
3. **Given** a model edited live on the Configuration page, **When** the page renders, **Then** that model shows the edited value and a source that says it was edited live.

---

### User Story 5 - The retired stack variable is refused (Priority: P2)

An operator who still sets the orchestrator's `AUTONOMOUS_PLAN_STACK` variable is refused at boot with a message naming `run.plan_stack` as the replacement.

**Why this priority**: Two sources for one setting would silently disagree. Refusing the old one with the fix in the message makes the cut safe.

**Independent Test**: Boot the orchestrator with the variable set and check it refuses to start, naming the variable and `run.plan_stack`.

**Acceptance Scenarios**:

1. **Given** `AUTONOMOUS_PLAN_STACK` is set, **When** the orchestrator boots, **Then** it refuses, naming the variable and `run.plan_stack`.
2. **Given** the variable is unset, **When** the orchestrator boots, **Then** boot is unchanged.

---

### User Story 6 - A run-defaults edit does not rebuild the image (Priority: P3)

An operator changes only `[run]` values and starts. The target image is reused.

**Why this priority**: Run defaults do not enter the image. A rebuild on such an edit would cost minutes for nothing.

**Independent Test**: Build the target image, edit only `[run]` values, start again, and check the image tag is unchanged and the image is reused.

**Acceptance Scenarios**:

1. **Given** a built target image, **When** only `[run]` values change and the target starts, **Then** the image tag is unchanged and the image is reused.

---

### Edge Cases

- The file sets a value equal to the built-in default: the source is still `file`, because that is where the value was declared.
- A run recorded a value, the operator then starts a new run (not resume or continue) of the same target: the recorded value of the old run is not consulted; the new run resolves from option, file, default.
- A parked run is continued after the file's `run.models` or `run.limits` changed and the container restarted: the continued run uses the new file values, since models and limits are not recorded.
- A run recorded before this change has no recorded value for a setting: resume and continue fall through to the file's value, then the default.
- A parked run's recorded value is no longer valid under today's rules: the recorded value is kept as it is today; the file's validation concerns only values the file supplies.
- The file sets `run.models.<phase>` for a phase and the operator edits a different phase's model live: each phase resolves independently.
- The operator edits `[run]` while the container runs: runs started afterwards still use the snapshot taken at container start; the Configuration page shows the snapshot's values with source `file`; the edit applies after `stop` and a new start.
- A `[run]` table is present but empty: it is valid and equals no table.
- A value has the wrong type (a string where a number is required): a violation naming the key, reported with the others.
- The snapshot reaches the orchestrator with a value its run-option rule rejects (rule drift or corrupt data): boot is refused naming the key; no run starts with that value.
- The wrapper cannot validate the file (stdlib parser missing): the start is refused as for any unvalidated file, before anything is created.
- `shell`, `console` and `release` read `[run]`; commands that never read the file (`build`, `stop`, `port`, `viewer`, `remote`, `rpc`, `test`, and the `volumes` and `reset-cache` reads of the `[[volume]]` table only) do not.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The target file MUST accept a `[run]` table with these keys: `plan_stack` (list of stack statements for the plan and tasks phases); `models.<phase>` for each of the eight routed phases (specify, clarify, plan, tasks, analyze, implement, converge, describe); `analyze` with `auto_remediation`, `auto_remediation_threshold`, `auto_remediation_attempt_limit`, `auto_remediation_model` and `auto_remediation_exhaustion_policy`; `clarify` with `interactive`, `answer_timeout_s` and `max_rounds`; `limits` with `phase_timeout_min`, `implement_chunk_timeout_per_task_min` and `implement_max_turns`.
- **FR-002**: Each value MUST be validated on the host with the same rules as its run option, so an invalid value refuses the start instead of failing at the phase that would use it.
- **FR-003**: Validation MUST report every violation of the file together, each naming its key, in the same single block and with the same closing line as the file's other violations, and MUST create nothing (no image, container, network, volume or run record).
- **FR-004**: An unknown key or an unknown phase under `run.models` MUST be a violation naming the key. `pr_base` and `pr_remote` MUST NOT be keys of the file.
- **FR-005**: A recorded setting (plan stack, auto-remediation, interactive clarify) MUST resolve in this order: explicit run option; on resume or continue, the value recorded with the run; the file's value; the built-in default. A per-phase model MUST resolve: live edit (FR-006); the file's value; the built-in default. A limit MUST resolve: the file's value; the built-in default. This slice adds no run option for models or limits (FR-011).
- **FR-006**: A model edited on the Configuration page MUST win over the file for the life of that container, as it wins over the default today.
- **FR-007**: The Configuration page MUST show, for each setting named in FR-001, the value a run started now would use and its source: file or default (and, for a model, that it was edited live). Run Detail MUST show, for each setting the run records (plan stack, the auto-remediation settings and the interactive-clarify settings), its value and its source: run option, recorded, file or default. Models and limits are not recorded (FR-014), so Run Detail does not show them.
- **FR-008**: The orchestrator MUST refuse to boot when `AUTONOMOUS_PLAN_STACK` is set, naming the variable and `run.plan_stack`.
- **FR-009**: Changing only `[run]` values MUST NOT change the target image identity; the image is reused.
- **FR-010**: A target with no `[run]` table MUST behave byte-identically to today for every setting, each shown with source `default`.
- **FR-011**: This slice MUST NOT introduce a new run setting; it only adds a source for settings that already exist.
- **FR-012**: The refusal for an invalid value and the refusal for the retired variable MUST be rendered like every other refusal reason, naming the key or variable and what to do.
- **FR-013**: The file's `[run]` values MUST be the snapshot validated by the wrapper at container start; an edit to the file while the container runs MUST NOT change any setting until the container restarts. The orchestrator MUST NOT read the TOML file itself.
- **FR-014**: A run MUST store, for each setting it records, the source the value was captured from (run option, file or default), so Run Detail shows the original source after the run ends. On resume or continue, a value taken from the record MUST show source `recorded`. A record written before this change MUST still load, and its settings MUST show source `recorded`.
- **FR-015**: The orchestrator MUST decode the `[run]` snapshot strictly at boot and MUST refuse to boot, naming the offending key, when any value fails its run option's rule. A guard test MUST prove that the host validation and the orchestrator's run-option rules accept and reject the same values for every key in FR-001.

### Key Entities

- **Run default**: A value declared in the target file's `[run]` table for a setting that already exists as a run option or configuration value.
- **Setting source**: The label saying which of the four places supplied a setting's effective value: run option, recorded, file, default (plus live edit for models).
- **Recorded value**: The value a run committed to when it started, kept so resume and continue do not change a parked run's behavior. Stored together with the source it was captured from (run option, file or default); a record without a source (written before this change) reads as source `recorded`.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: An operator sets every `[run]` default once in the tracked file and starts runs with zero run options retyped, with every setting resolving to the file's value.
- **SC-002**: For every setting, a test of each source that applies to it under FR-005, and of every pair of those sources that disagree, shows the winner in the order FR-005 gives for that setting in 100% of cases.
- **SC-003**: A parked run continued after the file's value changed keeps its recorded value in 100% of cases, for every setting the run records (plan stack and the auto-remediation and interactive-clarify settings); models and limits follow the file snapshot.
- **SC-004**: Every invalid `[run]` value is refused at start, all violations in one pass, with nothing created, in 100% of tested cases; no invalid file value reaches a phase.
- **SC-005**: The operator can name the source of any listed setting from the Configuration page (every listed setting) or Run Detail (recorded settings) alone, without reading the file or the run record.
- **SC-006**: A start with no `[run]` table and no retired variable is byte-identical to a start before this change, except that the run record now carries each setting's source (`default` or `run option`).
- **SC-007**: An edit confined to `[run]` produces no image rebuild.

## Assumptions

- The file, its validation and its start refusal already exist (spec 052); this slice adds one table to what they validate.
- "The same rules as its run option" means the rules the orchestrator already applies to that option today; the file introduces no looser or stricter rule.
- Stack statements in `run.plan_stack` keep the shape the retired variable carries today, expressed as a list.
- Recorded values come from the run record that resume and continue already read; no new record is needed for settings that are already recorded.
- The per-phase models (`run.models`) and the limits (`run.limits`) are not recorded with a run, today or after this change; on resume and continue they resolve from a live model edit (models only), then the file snapshot, then the default; neither has a run option.
- Only operator-checkout files are read, as for the rest of the file (spec 052).
- The source label set is run option, recorded, file, default; the live edit of a model is shown as an additional label, since it already exists today.
- The run record gains the source of each captured setting (store schema v10 → v11); records written before this change still load and show source `recorded`.
- The constitution and docs are amended in the slice that removes the old surfaces, not here, except where the retired variable's refusal needs a docs line.
