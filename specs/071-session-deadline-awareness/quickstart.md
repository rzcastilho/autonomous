# Quickstart: validating 071

Prerequisites: a checkout on `071-session-deadline-awareness`, `mise trust mise.toml` done once, and
`mise exec -- mix deps.get`. Every command runs through mise.

## 1. Hermetic suite (default)

```bash
mise exec -- mix compile          # warnings_as_errors
mise exec -- mix test
```

The suite must pass with the new tests listed in each contract's "Tests" section. The ones that
prove the user stories:

| Story | Proof | Expected |
|---|---|---|
| US1 | `FakeAcp` scenario: the call arrives empty and the update carries `{"command": "sleep 5"}`; deadline 1 s | the conversation file has a `tool_input` entry for the call; `end.running[0].input.command == "sleep 5"`; the Transcripts row reads `Bash(sleep 5)` (contracts/conversation-recording.md) |
| US1 | pre-071 golden conversation file | renders byte-identically (FR-005) |
| US2 | same scenario through `FeatureRunner` on a bugfix `test` phase | the terminal reason is `{:deadline_exceeded, :test, %{deadline_ms: 1000, running: %{command: "sleep 5", …}}}`; `Report.format_reason/1` gives `test deadline exceeded after <1 min (last command still running for <1 min: sleep 5)`; status and retry count equal to a pre-071 run (FR-011) |
| US2 | an sdd phase with no open call at the cut | `… deadline exceeded after <1 min` with no parenthetical |
| US2 | chunk scenario reaching the no-progress limit by deadlines | `{:deadline_exceeded, %TaskPhaseRef{}, %{no_progress: L, …}}` |
| US3 | `PhaseRequest` with `now: ~U[2026-12-19 14:52:30Z]`, `deadline_ms: 3_000_000` | every builder's prompt ends with `stopped at 2026-12-19 15:42 UTC (50 min …)`; no prompt contains `explicit long \`timeout\``; the bugfix report phases carry the draft block |

Targeted runs:

```bash
mise exec -- mix test test/autonomous/harness/events_test.exs
mise exec -- mix test test/autonomous/conversation_recorder_test.exs
mise exec -- mix test test/autonomous/deadline_outcome_test.exs test/autonomous/running_calls_test.exs
mise exec -- mix test test/autonomous/pipeline_test.exs test/autonomous/chunking_test.exs
mise exec -- mix test test/autonomous/phase_request_test.exs
```

## 2. Console check (by hand)

Run the US2 scenario once against a dev console (`mise exec -- iex -S mix`, or the container
console) and open:

- **Run Detail** for the run: the feature reason row shows the deadline sentence.
- **Mission Control**: the parked banner shows the same sentence (no `inspect` term).
- **Escalations**: the reason for the feature, same sentence.
- **Transcripts / `/live`** for the cut session: the status line reads
  `deadline exceeded · last command still running for … : sleep 5`, and the call row reads
  `Bash(sleep 5)` with the `running at end` marker.

## 3. Harness capability check (US4, opt-in, real CLI)

Run in the container (see `docs/container.md`), with a logged-in CLI:

```bash
mise exec -- mix test --include integration test/integration/harness_contract_test.exs
```

Then read `tmp/harness-contract-observation.json` keys `q6` and `q7`, and write the answers into
`docs/harness-contract.md` sections Q6 and Q7 (contracts/harness-probe.md section 2). The check
passes when both sections exist, each with its observation.

## 4. Replay of the incident shape (SC-004, optional, real CLI)

Run a bugfix single spec against `../ledgerlite` with `phase_timeout` lowered to 3 min, and a bug
whose test step runs a long command (for example a `sleep 400` wrapped in the test script).
Expected:

- the feature fails `{:deadline_exceeded, :test, …}`, naming the command;
- `.specify/bugs/<id>/test.md` exists in the kept worktree as a draft.
