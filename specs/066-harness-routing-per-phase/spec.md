# Feature Specification: Harness routing per phase

**Feature Branch**: `066-harness-routing-per-phase`

**Created**: 2026-11-30

**Status**: Draft

**Input**: User description: "Let a target say which coding-agent harness runs each phase (for example plan on Claude Code, implement on Codex), the same way it already says which model runs each phase. Second of five stacked features; stacked on 065."

## Context

After feature 065 every session goes through one module and one harness library that already knows several harnesses. What is still fixed to Claude Code is spread through the orchestrator: the skill invocation text in prompts, the Spec Kit directory the preflight looks for, the model names accepted, the credential names that are masked, the tool names the console summarizes. This feature gathers those into one description per harness and adds the routing keys. It adds no harness: with no route set, nothing changes. Features 067 to 069 each add one harness by adding one description, one image recipe and its credentials.

What this feature replaces: the fixed `claude` choice at the session boundary, the single list of model names repeated in five places, the fixed `.claude/skills` scaffold check, and the fixed skill names in prompts.

## Clarifications

### Session 2026-12-01

- Q: Can `claude` be left out, and which harness runs a key with no route, including `init` (which runs before `.autonomous.toml` exists)? → A: Everything is configurable with a default. A repo sets `run.harness.default` (itself defaulting to `claude`) and per-key routes in its file; `claude` may be omitted. `init` takes its harness from `scripts/autonomous init --harness <name> [--model <m>]` (default `claude`), since no target file exists yet. The base image contains every supported harness, so `init` can run on any of them.
- Q: Does `image.harnesses` still exist once the base image holds every harness? → A: No. The harnesses a run uses are derived from `run.harness.default` plus the per-key routes; there is no separate declaration, and no harness setting affects the image.
- Q: Which model runs a key whose routed harness is not Claude Code when `run.models.<key>` is unset? → A: The routed harness's own default for that key. Each harness description carries default models per key (as Claude Code's do today); `run.models.<key>` overrides and is validated against the routed harness. A default of one harness is never applied to another.
- Q: Which keys route the sessions that are not pipeline phases (remediation, auto-remediation, PR description)? → A: Their own keys under `run.harness`: `run.harness.remediation`, `run.harness.auto_remediation` and `run.harness.describe`, beside the pipeline phases. Their model sources stay as today (target phase model, `run.analyze.auto_remediation_model`, `run.models.describe`); an explicit model is validated against the session's own route, and an unset one takes that harness's default for the key.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - A target declares its harnesses and routes phases to them (Priority: P1)

An operator edits `.autonomous.toml`. Under `[run]` they route phases (`harness.plan = "claude"`, `harness.implement = "codex"`), optionally set a default (`harness.default = "codex"`), and name a model per phase as today. On the next start each phase's session runs on the harness routed to it. A key with no route runs on the target's default harness, `run.harness.default`, which itself defaults to `claude`.

**Why this priority**: This is the feature. The target file is the one place a target's needs are stated, and the harness is a need.

**Independent Test**: With a stub second harness registered for tests, declare both, route one phase to it, start a run and check which harness each session used.

**Acceptance Scenarios**:

1. **Given** `run.harness.implement = "codex"` and no default, **When** a feature runs, **Then** implement chunks run on Codex and every other phase on Claude Code.
2. **Given** no `run.harness` table, **When** a feature runs, **Then** every session runs on Claude Code and every container argument, session request and image tag is byte-identical to feature 065.
3. **Given** a route for `analyze`, **When** the auto-remediation loop runs, **Then** the corrective step and the re-run of analyze use the routes of their own keys, not the route of another phase.
4. **Given** `run.harness.remediation`, `run.harness.auto_remediation` or `run.harness.describe`, **When** that session runs, **Then** it uses its own route, and `run.harness.default` when it has none; it never takes the route of the phase it corrects.
5. **Given** `init`, **When** it runs, **Then** it uses the harness named by `--harness` (default `claude`) and the model named by `--model` (default: that harness's default for `init`); `run.harness.init` in the file is refused, as `run.models.init` already is, because `init` runs before the file exists.
6. **Given** `run.harness.default = "codex"` and no per-key route, **When** a feature runs, **Then** every session runs on Codex.

---

### User Story 2 - A wrong declaration is refused before anything starts (Priority: P1)

The start validates the declaration with every other table of the file and reports all violations in one block: an unknown harness name, a model name the routed harness does not accept, a route for a key that does not exist. Nothing is built or started.

**Why this priority**: A route the system cannot honour must not be accepted and found out at the first session, hours into a run.

**Independent Test**: Start with each kind of wrong declaration. Check the exit code, the reason text and that no container, image, volume or network was created.

**Acceptance Scenarios**:

1. **Given** `run.harness.plan = "cursor"`, **When** a start is attempted, **Then** it is refused naming `run.harness.plan`, the value and the accepted names.
2. **Given** `run.harness.default = "cursor"`, **When** a start is attempted, **Then** it is refused the same way, naming `run.harness.default`.
3. **Given** `run.models.plan = "opus"` and `run.harness.plan = "codex"`, **When** a start is attempted, **Then** it is refused naming `run.models.plan` and the harness whose rules it fails.
4. **Given** a phase routed to a harness other than Claude Code with no model named for it, **When** the phase runs, **Then** its session uses that harness's default model for the phase, taken from the harness description; a Claude Code default is never carried to another harness.
5. **Given** several violations, **When** a start is attempted, **Then** all are listed, with the closing line used for every target-file refusal.
6. **Given** the same file read by the run-defaults decoder inside the container, **When** it is decoded, **Then** it accepts and refuses exactly what the start validator does.

---

### User Story 3 - The target must be ready for every harness it routes to (Priority: P1)

Before a run, resume, continue or single-spec start, the preflight checks the Spec Kit integration of every harness the run routes to: its skills or commands directory, committed in the target. A worktree created for a feature is checked for the same directories. The refusal names the harness, the directory and the Spec Kit command that installs the integration.

**Why this priority**: A phase routed to a harness whose Spec Kit commands are not in the target produces a successful transcript and an empty tree, the failure class the artifact gate exists for. It must fail at the start, not at the gate.

**Independent Test**: Route one phase to a second harness in a target that has only the Claude Code integration; start a run.

**Acceptance Scenarios**:

1. **Given** a route to a harness whose integration directory is missing in the target, **When** a run is started, **Then** it is refused naming the harness and the directory, and nothing is created.
2. **Given** a supported harness that neither the default nor any route names, **When** a run is started, **Then** its integration directory is not required.
3. **Given** a parked run whose target file gained a route since it parked, **When** it is continued, **Then** the same check runs against the still-parked run and a refusal leaves it parked and unchanged.
4. **Given** two harnesses whose integrations share one directory, **When** both are routed to, **Then** the check passes once the shared directory is present.

---

### User Story 4 - Each session speaks its harness's dialect (Priority: P1)

The prompt of a phase invokes the Spec Kit command in the form its harness understands, and names tools in terms its harness uses or in neutral terms. The session gets unattended approval by the means its harness needs. The shell time limits, the path prefix, the conversation record, the gates and the retries are the same for every harness.

**Why this priority**: The same prompt text does not invoke the same command on two harnesses. Without this, a route is accepted and the session does the wrong thing.

**Independent Test**: Build the request for one phase under each registered harness; compare the invocation line, the approval options and the environment.

**Acceptance Scenarios**:

1. **Given** a phase routed to a harness, **When** its prompt is built, **Then** the Spec Kit command is written in that harness's invocation form.
2. **Given** a prompt block that names a tool of one harness, **When** the phase is routed to another, **Then** the block names that harness's tool or uses neutral wording.
3. **Given** any harness, **When** a session runs, **Then** the branch-drift, incomplete-session, artifact, backgrounded-command and missing-dependency checks apply, each either working or documented as not available for that harness.
4. **Given** a check that depends on one harness's wording, **When** the session ran on another harness, **Then** the check is skipped rather than misfiring, and the harness's description says so.

---

### User Story 5 - The operator can see and change which harness ran what (Priority: P2)

Run Detail shows the harness of each phase attempt beside its model. The Configuration page shows the route of each phase and where it came from (run option, file, default). The report and the pull-request body name the harnesses that produced the change. A run option can override a route for one run, with the precedence that models already follow.

**Why this priority**: When phases run on different harnesses, "which one wrote this" is the first question after a failure.

**Independent Test**: Run a feature with two harnesses; read Run Detail, Configuration, the report and the PR body.

**Acceptance Scenarios**:

1. **Given** a finished run, **When** Run Detail is opened, **Then** each attempt shows its harness and model.
2. **Given** an attempt recorded before this feature, **When** it is shown, **Then** it shows Claude Code.
3. **Given** a route set by a run option and a different one in the file, **When** the run starts, **Then** the run option wins, the checkpoint records it, and Configuration shows its source.
4. **Given** a pull request for a feature built on two harnesses, **When** its body is written, **Then** it lists the harness per phase.
5. **Given** a resume of a feature, **When** it restarts at its checkpointed phase, **Then** routes follow FR-006: a run option given to the resume wins, else the route recorded in the checkpoint, else the file, else the default. Unlike models, which are not checkpointed and follow live edit then file on resume, a recorded route keeps a feature on its harness unless the operator overrides it.

### Edge Cases

- A supported harness that no key uses: it is in the base image, no preflight directory and no credential is required, no session uses it.
- An edit to `run.harness` never rebuilds the image: every harness is in the base image and no harness setting enters the image plan.
- A harness that the default or a route names has no usable credentials in the container: the start refuses naming the harness and the variable or login it needs, before any run.
- A model routed for a phase is edited live in the console: the edit is validated against the phase's harness.
- An older record names a model without a harness: it loads as Claude Code.
- The retired setting names stay refused; this feature adds none to that list.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The harnesses a run uses MUST be derived from `run.harness.default` and the per-key routes. There MUST be no separate harness declaration, and no harness setting MUST enter the image plan or change the image tag.
- **FR-002**: `.autonomous.toml` MUST accept `run.harness.default` (default `claude`) and `run.harness.<key>` for each pipeline phase (`specify`, `clarify`, `plan`, `tasks`, `analyze`, `implement`, `converge`, `describe`) and for `remediation` and `auto_remediation`. The model of a remediation session (the target phase's `run.models.<phase>`) and of an auto-remediation session (`run.analyze.auto_remediation_model`) MUST be validated against that session's own route; when unset, an auto-remediation session MUST take its routed harness's default model for `auto_remediation`, and a remediation session its routed harness's default model for the target phase. A key with no route MUST use `run.harness.default`. A value MUST name a supported harness (one that has a description). `run.harness.init` MUST be refused.
- **FR-002a**: `scripts/autonomous init` MUST accept `--harness <name>` (default `claude`) and `--model <m>`, validated against the same harness descriptions and model rules before any container starts. The base image MUST contain every supported harness, so that `init` can run on any of them.
- **FR-003**: `run.models.<key>` MUST be validated against the rules of the harness routed for that key. A key with no `run.models.<key>` MUST use the default model that the routed harness's description gives for that key; a default of one harness MUST never be applied to another.
- **FR-004**: The start validator and the in-container decoder MUST apply the same rules; a parity test MUST keep them equal.
- **FR-005**: Everything the orchestrator needs to know about one harness MUST live in one description: its name, Spec Kit integration directory and install hint, command invocation form, model rules and default model per key, unattended-approval means, credential variable names, tool vocabulary for the console, and which wording-dependent checks apply. No other module MUST branch on a harness name.
- **FR-006**: The harness of a session MUST be resolved per key with the precedence run option, recorded checkpoint, file, default, and its source MUST be recorded as model sources are.
- **FR-007**: Preflight and the worktree scaffold check MUST require the integration directory of every harness the default or a route names, and no other.
- **FR-008**: A harness that the default or a route names, whose credentials are not usable MUST refuse the start naming the harness, by a check that sends no prompt.
- **FR-009**: The harness MUST be recorded on every phase attempt (store schema v12). Earlier records MUST read as Claude Code.
- **FR-010**: Run Detail and Configuration MUST show the harness of every attempt and every route. The report and the pull-request body MUST name the harness per phase when any attempt of the feature ran on a harness other than `claude`; otherwise they stay as in feature 065.
- **FR-011**: Credential masking MUST cover the credential variables of every supported harness, and those variables MUST be inherited by sessions and by no helper that does not need them.
- **FR-012**: With no new key in the file, every argv, session request, prompt, image tag, report and pull-request body MUST be byte-identical to feature 065. Console pages are the one exception: Run Detail and Configuration gain the harness (FR-010).
- **FR-013**: The constitution MUST be amended where it states model routing and the target file's tables.

### Key Entities

- **Harness description**: the single per-harness record of FR-005.
- **Harness route**: the harness chosen for one key, with its source; a key with no route takes `run.harness.default`.
- **Routed harnesses**: the default plus every per-key route; decides the preflight directories and the credential checks. Not a setting of its own.
- **Phase attempt**: gains the harness that ran it.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A target file with no new key produces the same image tag and byte-identical container arguments as before the feature.
- **SC-002**: 100% of wrong declarations listed in User Story 2 are refused before any container, image, volume or network exists.
- **SC-003**: A search of the source tree finds harness names branched on in one module only.
- **SC-004**: Every phase attempt of a run with two harnesses shows the correct harness in Run Detail.
- **SC-005**: Adding a harness in a later feature needs no change to the pipeline, the gates, the recorder or the console.

## Assumptions

- This feature ships with Claude Code as the only real harness. Tests use a stub harness registered only in the test environment.
- Harness names are `claude`, `codex`, `gemini` and `antigravity`; the validator accepts a name only once its description exists, so 066 alone accepts `claude`.
- Every supported harness is installed in the base image, because `init` runs before a target file exists and may be asked for any harness. Each later feature (067 to 069) adds its harness to the base image; 066 changes the base image in no way.
- Model rules per harness are a fixed list where the harness has stable aliases and a pattern otherwise; the harness library validates nothing itself.
- Interactive clarify, the reviewer and the analyze gate are unchanged; they read artifacts, not harness output.
- A harness's own instruction file in the target (`CLAUDE.md`, `AGENTS.md`, `GEMINI.md`) is the target's business; the orchestrator neither requires nor writes one.
