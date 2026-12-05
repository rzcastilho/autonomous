# Quickstart: validating 065

Prerequisites: `mise exec --` toolchain, a C/C++ compiler (`build-essential`), Python ≥ 3.11,
the container (`scripts/autonomous`) with a Claude login for the real-CLI steps.

## 1. Observation first (US1) — real CLI, in the container

```bash
scripts/autonomous build
scripts/autonomous shell --target ../ledgerlite
mise exec -- mix test --include integration test/integration/harness_contract_test.exs
```

Expected: five tests pass; `tmp/harness-contract-observation.json` holds the pin, CLI and
`claude-agent-acp` versions, event types and the five answers. Rewrite
`docs/harness-contract.md` from it. If Q1 or Q2 fails: stop, record the reason, build nothing
else (US1 AS2). See `research.md` R13.

## 2. Hermetic suite (SC-005, SC-006)

```bash
mise exec -- mix deps.get && mise exec -- mix compile
mise exec -- mix test
```

Expected: green with no CLI and no network. Includes `harness_boundary_guard_test`,
`conversation_coverage_test`, `harness_request_test`, `acp_adapter_pin_test`, the fake-ACP
LedgerLite dry run (same terminal statuses as before: clarify trap `:escalated`, constitution
Critical `:halted`, SC-001 part 1).

```bash
grep -rlE 'Jido\.Harness|Jido\.Claude|ClaudeAgentSDK' lib/   # → lib/autonomous/harness.ex only
```

## 3. Deadline and death (US3)

```bash
mise exec -- mix test test/autonomous/phase_session_test.exs test/autonomous/session_death_test.exs
```

Expected: `stall` scenario with a short deadline fails `:deadline_exceeded`, and no
`fake_acp_agent.py` process of that session exists within 15 s (SC-002, checked with `ps`);
`exit_before_init` fails `{:session_died, :start_failed, excerpt}` in < 10 s with the scenario's
stderr in the excerpt and is retried once (SC-003); killing the fold task leaves no agent
process.

## 4. Recording (US4)

Start a console run on LedgerLite (container). Open `/live` during a phase: rows stream, status
line shows model, tokens, activity. After it ends, Run Detail → conversation: each tool call
paired with its result, a denied `Agent` request shown as a permission row. Open a pre-065
conversation (`test/fixtures/conversations/043_sample.jsonl`): renders as before. A header with
`"version":4` is refused naming 4.

## 5. Settings and cost (US5, US6)

- `.autonomous.toml` with `[run.limits] implement_max_turns = 50` ⇒ start refused (exit 2) naming
  `run.limits.implement_max_turns`.
- `mise exec -- mix test test/autonomous/cost_test.exs`: `reported_cost`, `priced_tokens` and
  unpriced scenarios give labels `reported`, `from tokens`, `estimate`; a pre-065 `:actual`
  record renders `reported`.

## 6. One real run and smoke (SC-001 part 2, SC-007)

```bash
scripts/autonomous console --target ../ledgerlite   # run the backlog once
scripts/container-smoke.sh                           # every hook
```

Record the LedgerLite outcome (statuses per feature) in the PR description.
