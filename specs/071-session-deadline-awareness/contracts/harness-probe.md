# Contract: Harness capability check (US4)

Covers: FR-016 to FR-018. Nothing here changes runtime behaviour.

## 1. Probes (opt-in, `--include integration`)

They are added to `test/integration/harness_contract_test.exs` and write to the same observation
JSON (`tmp/harness-contract-observation.json`) under keys `q6` and `q7`.

| Probe | Drive | Record |
|---|---|---|
| **Q6**: shell input at permission time | prompt one mutating `Bash` command (`touch q6.txt`; read-only ones such as `echo` raise no request); answer the `:approval_requested` | the request's `tool_call` map: `rawInput`, `title`, `kind`, whether `rawInput.command` is present; and whether a later `tool_call_update` carried it |
| **Q7**: message mid-turn | prompt `sleep 20` in the foreground; once its `tool_call` is seen, `Jido.Harness.Session.steer(session_id, "reply STEERED when you can")` | the return value (`{:ok, turn_id}`, `{:error, :unsupported…}`, `{:error, :no_active_turn}`), and whether `STEERED` appears in the turn's output text |

The probes call `Jido.Harness` directly from `test/`. `lib/autonomous/harness.ex` stays the only
module under `lib/` naming it (`harness_boundary_guard_test`).

## 2. Record (`docs/harness-contract.md`)

Two sections, `### Q6` and `### Q7`, in the format of Q1–Q5:

- a one-line answer (**yes**, **no** or **workable with a limit**);
- the observation behind it (the event or return value seen);
- the versions table row used: harness SHA, `claude-agent-acp`, `claude`.

The static reading at the pinned SHA (research R10) is stated as context, and is never the
answer by itself.

## 3. Non-goals (FR-018)

- No change to `ShellTimeouts`, `Harness.Permission` or `Harness.session/2`.
- No `steer`/`follow_up` call outside the probe.
- The next feature decides from Q6/Q7 whether to build remaining-time caps or a wrap-up message.
