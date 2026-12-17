# Contract: operator interface (070)

## `Autonomous.run_spec/2`

```elixir
run_spec(description, workflow: :bugfix)                  # pasted report
run_spec(nil_or_extra_text, issue: 42, workflow: :bugfix)  # issue is the report (051)
run_spec(description, workflow: :bugfix, bugfix_max_attempts: 3)
```

| Input | Result |
|---|---|
| `workflow:` absent or `:sdd`/`"sdd"` | today's behaviour, byte-identical |
| `:bugfix`/`"bugfix"` | bugfix feature |
| anything else | `{:error, {:invalid_workflow, v}}`, nothing created |
| `workflow:` on `run/1`, `continue_run/1`, `resume/2`, `resume_run/1` | `{:error, {:unsupported_option, :workflow}}` |
| `bugfix_max_attempts:` outside 1..5 | refused like the other run limits |
| bug skills missing in the target | `{:error, {:preflight, [{:bugfix_skills_missing, …}]}}` |

## `Autonomous.resume/2` for a bugfix feature

- No `:from`: checkpointed `{phase, bugfix_attempt}`.
- `from: :assess | :review | :fix | :test`: that phase of the checkpointed attempt.
- `from:` a spec-driven phase: `{:error, {:unknown_phase, p}}` naming the bugfix phases.
- `prompt:` guidance is appended to the resumed phase's prompt (existing behaviour).

## `.autonomous.toml`

```toml
[run.models]
assess = "opus"
review = "opus"
fix = "sonnet"
test = "sonnet"

[run.bugfix]
max_attempts = 2

[run.harness]
review = "claude"
```

Both validators (`scripts/target_file.py check`, `RunDefaults.decode/1`) accept exactly these keys
with identical verdicts (`run_defaults_parity_test`).

## Console

- Trigger → single spec: "Kind of work" option group, *Feature (spec-driven)* (default) or
  *Bug fix*. Shown for pasted text and for issues.
- Mission Control / Pipeline / drawer: a bugfix row shows four cells, assess · review · fix ·
  test, with `attempt k/n` under assess.
- Run Detail: chip `bug fix · attempt k`; attempt rows `phase #NN · attempt k`.
- Escalations: plain-language reason; resume select lists the bugfix phases.

## Pull request body (bugfix only, before the issue line)

```markdown
## Bug fix

Severity: high · attempts used: 2 of 2

- Assessment: `.specify/bugs/014-login-timeout-2/assessment.md`
- Review: `.specify/bugs/014-login-timeout-2/review.md`
- Fix: `.specify/bugs/014-login-timeout-2/fix.md`
- Test: `.specify/bugs/014-login-timeout-2/test.md`
```

## Target prerequisite

```bash
specify extension add bug   # in the target, committed; autonomous never installs it
```
