# Research: Run defaults in the target file

All Technical Context unknowns are resolved below. Each entry: Decision, Rationale, Alternatives.

## R1. How the `[run]` snapshot reaches the orchestrator

**Decision**: A new subcommand `target_file.py run-defaults --repo <target>` prints the validated
`[run]` table as JSON v1 (contracts/run-defaults-json.md) on stdout. `scripts/autonomous` calls it in
`target_file_check` right after `check` succeeds and exports `AUTONOMOUS_RUN_DEFAULTS` only when the
output is non-empty (no `[run]` table, or an empty one, prints nothing). `compose.target-image.yaml`
passes the variable by name next to `AUTONOMOUS_DECLARED_ENV`. `config/runtime.exs` captures it into
`:run_defaults_raw` and deletes it from the OS env, outside the `:test` gate, like the 054 variable.

**Rationale**: Same pattern as 054 (declared environment): the wrapper is the only TOML reader
(FR-013, constitution III limit (1)), the value is fixed for the life of the VM (clarification 1), and
no session inherits it (`session_env_inheritance_test` gains the name). Every start already adds
`compose.target-image.yaml` (053), so no new overlay. A separate subcommand keeps `check`'s stdout
contract (capabilities line, 055) untouched.

**Alternatives**: Extend `check --print-capabilities` output (mixes two contracts on one stream);
write a file under the state root (needs the segment, which is only known after the identity lookup,
the 058 problem); let Elixir read the TOML (forbidden by FR-013).

## R2. Where the snapshot applies in Elixir, and how precedence falls out

**Decision**: `Autonomous.Application.start/2` calls `RunDefaults.boot!/0` before any child starts.
It decodes `:run_defaults_raw` strictly (R3); on success it writes each file value into the app env
key the matching `Config` accessor already reads (`:plan_stack`, `:models` merged per phase,
`:auto_remediation*`, `:interactive_clarify`, `:clarify_*`, `:phase_timeout` and
`:implement_chunk_timeout_per_task` converted from minutes to ms, `:implement_max_turns`) and keeps
the decoded snapshot under `:run_defaults` for source labelling.

Resulting order, with no change to the resolution code paths:

1. explicit run option — `RunContext.capture/1` already prefers `opts`;
2. recorded value — `RunContext.merge/2` already fills from the record on resume/continue;
3. file value — now what `Config.*` returns when the snapshot sets the key;
4. built-in default — what `Config.*` returns otherwise.

A live model edit (`LiveConfig`) writes `:models` after boot, so it wins over the file for the life of
the container (FR-006) exactly as it wins over the default today.

**Rationale**: Smallest change that yields FR-005: one boot-time write, no new branch in any
consumer (`PhaseRequest.max_turns/1`, `Chunking.deadline_ms/2`, `FeatureRunner`, remediation actions
keep calling `Config`). Absent snapshot ⇒ no write ⇒ byte-identical (FR-010).

**Alternatives**: Teach every `Config` accessor to consult the snapshot (eleven accessors, same
result, more surface); resolve in `RunContext` only (models and limits are not in `RunContext`, so
they would need a second path).

## R3. Strict decode and the boot refusal (FR-015, FR-012)

**Decision**: `Autonomous.RunDefaults.decode/1` (pure) parses JSON v1 and validates every key with
the orchestrator's existing rules: `Remediation.Settings.validate/1` (threshold, attempt limit, model,
exhaustion policy), `InteractiveClarify.Settings.validate/1` (answer timeout, max rounds),
`Config.valid_models/0` and `Pipeline` routed phases for `models`, and the new rules in R4 for
`plan_stack` and `limits`. It collects every violation as `{key, value, reason}`. `boot!/0` raises
`RunDefaults.InvalidError` whose message is `Report.format_reason({:run_defaults_invalid,
violations})`, so boot stops naming each key (e.g. `run.analyze.auto_remediation_threshold`). An
unknown key or a version other than 1 is also a violation (corrupt data).

**Rationale**: Principle II — a value that would fail at a phase must not be carried inward;
clarification 4 chose refusal over ignore. Reusing the option validators means the orchestrator
rule *is* the run-option rule, not a copy.

**Alternatives**: Log and drop the bad key (silent divergence from what the operator declared);
validate lazily at first use (the failure the slice exists to move earlier).

## R4. Rules for keys that have no option validator today

**Decision**: `plan_stack`: a list of strings, each non-blank; `[]` is valid and equals no stack
(the default). `limits.phase_timeout_min`, `limits.implement_chunk_timeout_per_task_min`,
`limits.implement_max_turns`: integers `>= 1` (a TOML boolean is not an integer). These rules live
once in `RunDefaults` (Elixir) and once in `target_file.py`, held equal by the parity test (R6).

**Rationale**: Today these values are only read, never validated (`AUTONOMOUS_PLAN_STACK` is one
string wrapped in a list; limits come from `config.exs`). The spec example "a timeout that is not a
positive number" fixes the floor. No upper bound exists today, so none is added (FR-011 "no looser or
stricter rule" — the strictest rule the code relies on is `> 0`, `ShellTimeouts.for_deadline/1`).

**Alternatives**: Minutes as floats (TOML floats invite `0.5`; the deadline code works in whole ms
derived from minutes in config — integers keep one meaning); ms in the file (unreadable for operators,
and `config.exs` already writes `:timer.minutes/1`).

## R5. Source recording in the run record (FR-014, store v11)

**Decision**: Store schema v10 → v11 appends `speckit_run_settings.sources`: a string-keyed map from
each of the nine FR-001 recorded keys (`plan_stack`, the five `auto_remediation*`, `interactive_clarify`,
`clarify_answer_timeout_s`, `clarify_max_rounds`) to `"run_option" | "file" | "default" |
"recorded"`. Migration 11 is a plain transform: every v10 row gets `nil`, read as "every key
`recorded`" (clarification 2). `open_run` writes the capture sources. On `resume/2`,
`continue_run/1` and `resume_run/1` (same `run_key`, settings row not rewritten today), the facade
writes **only** the `sources` map again through `Writer.record_resume_sources/2`: a key whose value
came from the record → `"recorded"`; a key the record left `nil` that fell through → `"file"` or
`"default"`. Recorded values are never rewritten (no change to what a later continue keeps).
`pr_base`/`pr_remote` carry no source (not FR-001 settings).

**Rationale**: Run Detail must show the source after the run ends and after a continue, and only
record-taken values may say `recorded` (clarification 2). Rewriting the sources map alone keeps
today's value semantics byte-identical while telling the truth about where each effective value came
from (Principle VII).

**Alternatives**: Sources inside the `settings` map under a bookkeeping key (no schema bump, but the
spec fixes v11 and mixing value and metadata breaks `RunSettingsView`'s allowlist); keep the capture
source forever and never show `recorded` (contradicts clarification 2); rewrite values on resume
(changes what a later continue keeps — out of scope).

**Known limit (unchanged from today)**: an explicit option passed to `resume/2` applies to that
invocation only and is not written to the record; its row keeps the previous source and value.

## R6. Parity guard between host and orchestrator rules (FR-015, SC-004)

**Decision**: `test/autonomous/run_defaults_parity_test.exs` holds one case table per FR-001 key
(accepted and rejected values, including type confusions: `true` for an integer, `"2"` for 2, `0`,
upper/lower bounds, unknown phase, critical synonyms, mixed-case severities). For each case it writes
a target file, runs `target_file.py check` and asserts accept/reject, then feeds the same value to
`RunDefaults.decode/1` as JSON v1 and asserts the same verdict. A key added to either side without a
case fails the test (the test compares the key list of `RunDefaults.keys/0` with the case table).

**Rationale**: Two languages, one rule; drift is the main risk named in clarification 4. A table
test is hermetic (stdlib `python3`, already required by `target_file_py_test`).

**Alternatives**: Generate Python rules from Elixir (build step, new contract); call Elixir from the
wrapper (needs a VM on the host before the container exists).

## R7. Severity and policy spellings on the host

**Decision**: `target_file.py` accepts exactly what `Severity.parse/1` and
`Remediation.Settings.parse_policy/1` accept for strings: case-insensitive `low|medium|high|critical`
plus the critical synonyms listed in `Severity` (mirrored as a constant), and case-insensitive
`escalate|proceed`. The snapshot carries the operator's string unchanged; the Elixir decoder parses it.

**Rationale**: "Same rules as its run option" (FR-002). The parity table includes the synonyms and
mixed case so the constant cannot drift silently.

## R8. Source label for the Configuration page and live edits (FR-007, US4.3)

**Decision**: `Autonomous.SettingSource` (pure) answers `source(key, ctx)` for the Configuration page,
where `ctx` = `%{snapshot: RunDefaults.t() | nil, live_edited: MapSet.t(atom())}`: models →
`:live_edit` if the phase is in `live_edited`, else `:file` if the snapshot sets it, else `:default`;
other keys → `:file` / `:default`. `LiveConfig.dispatch({:models, …})` adds the edited phases to app
env `:models_live_edited`. Labels rendered: `run option`, `recorded`, `file`, `default`, `live edit`
(mono, Principle VII). The Configuration page shows the value a run started now would use (option and
recorded never apply there).

**Rationale**: Live edit already exists; tracking which phases were edited is the minimum needed to
label it truthfully. A value equal to the default but declared in the file is still `file` (edge case).

## R9. `AUTONOMOUS_PLAN_STACK` refusal (FR-008)

**Decision**: `config/runtime.exs` replaces the `AUTONOMOUS_PLAN_STACK` `case` with a refusal in the
existing retired-variable block (inside the `:test` gate, like `AUTONOMOUS_BUDGET_USD`): any value,
including empty, raises `AUTONOMOUS_PLAN_STACK is retired (059): declare run.plan_stack in the
target's .autonomous.toml. Remove it from the environment.` `docs/runbook.md` gains one line.

**Rationale**: Principle II "retired settings" rule; two sources for one setting would disagree
silently. Matches the 019/039 refusals byte-for-byte in form.

## R10. Image identity (FR-009)

**Decision**: No code change. `target_image.py` hashes `doc["image"]` and manager files only; `[run]`
never enters the plan. A test in `container_target_image_cli_test` asserts the tag is unchanged after a
`[run]`-only edit.

## R11. Commands that do not read `[run]`

**Decision**: Only `shell|console|release` call `run-defaults` (inside `target_file_check`, which only
those call). `volumes`/`reset-cache` keep reading the `[[volume]]` table only (058). Asserted in
`container_target_file_cli_test` by the `StubDocker`/python call log.
