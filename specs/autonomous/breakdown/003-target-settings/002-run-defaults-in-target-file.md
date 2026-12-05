# 003-target-settings / 002 — Run defaults in the target file

**Source:** [§ 2.5 Run-setting defaults](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#25-run-setting-defaults), [§ 6.4 Run-setting precedence](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#64-run-setting-precedence), [§ 6.6 Operator surface](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#66-operator-surface), [§ 8 Migration and removals](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#8-migration-and-removals)

**Prerequisites:** 001-mvp/003-declared-environment-in-console.md

## Prompt

> Run settings that are properties of a target, not of one run, are declared once in the target's `.autonomous.toml` and apply to every run of that target without being retyped. Today those defaults live in the orchestrator's own configuration, sized from particular targets, or in the orchestrator's `.env`.
>
> The file gains `[run]` tables. `run.plan_stack` is the list of stack statements given to the plan and tasks phases. `run.models.<phase>` sets the model alias of any of the eight routed phases (specify, clarify, plan, tasks, analyze, implement, converge, describe). `run.analyze` holds `auto_remediation`, `auto_remediation_threshold`, `auto_remediation_attempt_limit`, `auto_remediation_model` and `auto_remediation_exhaustion_policy`. `run.clarify` holds `interactive`, `answer_timeout_s` and `max_rounds`. `run.limits` holds `phase_timeout_min`, `implement_chunk_timeout_per_task_min` and `implement_max_turns`. Each value is validated on the host with the same rules as its run option, so an invalid value refuses the start instead of failing at the phase that would use it. `pr_base` and `pr_remote` are not keys of the file. Changing `[run]` does not change the target image hash.
>
> A setting resolves in this order: explicit run option; on resume or continue, the value recorded with the run; the file's value; the built-in default. A model edited on the Configuration page still wins for the life of that container. The Configuration page and Run Detail show, for each of these settings, its effective value and where it came from (run option, recorded, file, default). `AUTONOMOUS_PLAN_STACK` is retired and refused at boot naming `run.plan_stack`.
>
> Acceptance scenarios: when the file sets `run.models.implement = "opus"` and a run starts with no option, implement sessions use that alias and the page shows the source as file. When the same run is started with an explicit threshold option, the option wins over the file. When a parked run recorded threshold `high` and the file now says `critical`, continuing the run keeps `high`. When the file sets an unknown phase under `run.models`, the start is refused naming the key.

## Scope boundary

No new run setting is introduced; this slice only adds a source for settings that already exist.
