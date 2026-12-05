# Contract: `[run]` in `.autonomous.toml` and `target_file.py`

## Grammar

```toml
version = 1

[run]
plan_stack = ["Python 3 (standard library only: argparse, unittest)"]

[run.models]
implement = "opus"
describe = "sonnet"

[run.analyze]
auto_remediation = true
auto_remediation_threshold = "high"
auto_remediation_attempt_limit = 2
auto_remediation_model = "opus"
auto_remediation_exhaustion_policy = "escalate"

[run.clarify]
interactive = false
answer_timeout_s = 1800
max_rounds = 3

[run.limits]
phase_timeout_min = 50
implement_chunk_timeout_per_task_min = 4
implement_max_turns = 200
```

Every key is optional. `TOP_KEYS` becomes `("version", "image", "volume", "run")`. Key rules: see
[data-model.md §1](../data-model.md).

## `target_file.py check --repo <target> [--print-capabilities]`

- Validates `[run]` together with every other table; violations join the one existing block
  (052 format, closing line `nothing was started; fix .autonomous.toml and retry`), exit 2.
- Violation keys are dotted: `run.models.deploy: unknown phase (routed phases: specify, clarify, plan,
  tasks, analyze, implement, converge, describe)`, `run.analyze.auto_remediation_attempt_limit: must
  be an integer from 1 to 5`, `run.pr_base: unknown key`, `run.limits.phase_timeout_min: must be an
  integer >= 1`, `run: must be a table`.
- Ordering inside the block: after `[image]` and `[[volume]]` violations, in key order of
  data-model §1.
- stdout unchanged (capabilities line only).

## `target_file.py run-defaults --repo <target>` (new)

- Precondition: the wrapper calls it only after `check` exited 0. It re-parses and re-validates; any
  violation → same block on stderr, exit 2 (defensive; never reached in the wrapper flow).
- No `[run]` table, or an empty one → prints nothing, exit 0.
- Otherwise prints one line: the JSON v1 document of
  [run-defaults-json.md](run-defaults-json.md), exit 0.
- Reads only `.autonomous.toml` from `--repo`; no git, no docker, no network.

## Wrapper (`scripts/autonomous`)

In `target_file_check` (step 5, `shell|console|release` only), after `check`:

```sh
tf_run="$(python3 "$root/scripts/target_file.py" run-defaults --repo "$target")" || exit $?
if [ -n "$tf_run" ]; then AUTONOMOUS_RUN_DEFAULTS="$tf_run"; export AUTONOMOUS_RUN_DEFAULTS; fi
```

- `compose.target-image.yaml`: `AUTONOMOUS_RUN_DEFAULTS:` (name-only passthrough) on `dev`,
  `console`, `release`, next to `AUTONOMOUS_DECLARED_ENV`.
- No `[run]` ⇒ variable unset ⇒ docker argv byte-identical to 058.
- `build|stop|port|viewer|remote|rpc|test|volumes|reset-cache` never call `run-defaults`.
- Exit codes unchanged (2 for any violation; nothing created).
