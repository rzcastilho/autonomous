# Contract: phase-level retries with a pending drain (069)

## `PhaseStep.run/4`

After each session, `retry_reason/1` decides whether the attempt is worth repeating (unchanged).
Then:

| `retries > 0` | `retry_reason` | drain pending | Result |
|---|---|---|---|
| no | any | any | return agent as is (unchanged) |
| yes | `nil` | any | return agent as is (unchanged; covers drift, missing dependency, death under drain) |
| yes | a reason | no | log warning, retry (unchanged) |
| yes | a reason | **yes** | **log one info line naming the suppressed reason; return agent with `state.terminal_reason = {:halted, :superseded}`** |

The drain is read once per decision through `Workers.drain_requested?/0` (same predicate as the
death retry). The returned agent keeps every field of the last attempt (result, signals,
conversations), so the attempt is recorded as usual by the caller.

## `FeatureRunner` (non-implement phases)

Unchanged code path: `terminal_override/1` maps `{:halted, :superseded}` ahead of
`Pipeline.next/3`; `checkpoint_for/3` records the halt at the current phase; `drained?/2` makes the
exit a drain, not a terminal status (026).

## `AnalyzeRunner`

After every `PhaseStep.run/4` call for `:analyze` (first run and every re-analyze), when the
returned agent's `terminal_reason == {:halted, :superseded}`, call `halt(ctx, state, agent,
:superseded)` instead of `loop/3`'s `Remediation.next/2`. The disabled short-circuit
(`settings.enabled? == false`) needs nothing: it returns the `PhaseStep` agent directly.

## `FeatureRunner` pre-phase remediation

- `remediation_with_retry/8`: the transient-retry branch requires `not Workers.drain_requested?()`.
- `maybe_run_remediation/6`: after the remediation, when a drain is pending and the result is not
  a missing dependency and not a genuine (non-transient) error, return `{:halted, agent}`; the
  caller maps it to `{:halted, :superseded, agent}` without entering `loop/12`.
- Order: missing dependency ⇒ escalate; drain ⇒ halt (only for success or a suppressed transient
  retry); genuine error ⇒ fail.

## Unchanged, pinned by tests

- `SessionRetry.once/2` returns `:accept` for a death when `drain?: true`.
- `Remediation.next/2` returns `{:halted, :superseded, s}` for `drain?: true` after the error rows.
