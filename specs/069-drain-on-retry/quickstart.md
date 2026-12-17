# Quickstart: Drain is honoured at every retry

## Prerequisites

- `mise trust mise.toml` once; `mise exec -- mix deps.get`.

## 1. Decision tables (pure)

```bash
mise exec -- mix test test/autonomous/chunking_test.exs
mise exec -- mix test test/autonomous/session_retry_test.exs test/autonomous/remediation_test.exs
```

Expected: the "row 7 — drain requested (026, 069)" describe passes, including the halt rows, the
failure-wins rows and the no-drain parity sweep ([contracts/chunking-drain.md](contracts/chunking-drain.md)).

## 2. Runners (FakeAcp)

```bash
mise exec -- mix test test/autonomous/phase_step_test.exs \
  test/autonomous/chunk_runner_test.exs \
  test/autonomous/analyze_runner_test.exs \
  test/autonomous/feature_runner_test.exs
```

Expected:

- an implement chunk session that times out with a drain pending is followed by **no** second
  session; the step ends `{:halted, :superseded}`;
- resuming that feature dispatches the interrupted task phase first;
- a phase session that fails transiently (or ends backgrounded, with outstanding work, or with an
  unfilled template) with a drain pending is not retried; the feature halts at that phase;
- an analyze session in the same situation halts instead of gating;
- a pre-phase remediation with a drain pending starts no retry and no target phase.

## 3. Drain bound

```bash
mise exec -- mix test test/autonomous/supersession_drain_test.exs
```

Expected: `Workers.drain/1` returns `:ok` for a worker whose current session ends `:exhausted`
with a drain pending, within that session's deadline plus grace.

## 4. Full suite

```bash
mise exec -- mix test
```

Expected: green; the only pre-existing assertion that changes is the 026 test "does not fire
mid-scope (an exhaustion continuation ignores it)".
