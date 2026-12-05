# Quickstart: validate harness routing per phase

Prerequisites: `mise trust mise.toml`; image built (`scripts/autonomous build`); a target with
Spec Kit for Claude Code committed (`.specify/`, `.claude/skills/`). Contracts:
[harness-description](contracts/harness-description.md),
[target-file-run-harness](contracts/target-file-run-harness.md),
[init-harness-options](contracts/init-harness-options.md).

## 1. Hermetic suite (stub harness)

```bash
mise exec -- mix test
```

Expected: green. Covers, with the `stub` harness from `test/support/harnesses/`:
routing per key (US1-1, -3, -4, -6), refusals (US2), preflight dirs (US3), invocation/approval
per harness (US4), Run Detail/Configuration/report/PR (US5), parity of both validators
(`run_defaults_parity_test`, `harness_catalog_parity_test`), the name guard
(`harness_name_guard_test`, SC-003), migration 12, and the FR-012 goldens.

## 2. No-new-key identity (SC-001, FR-012)

```bash
mise exec -- mix test test/autonomous/harness_request_test.exs test/autonomous/target_image_py_test.exs \
  test/autonomous/container_target_file_cli_test.exs test/autonomous/prompt_text_test.exs
```

Expected: v3 request, every rendered prompt, wrapper argv and image tag equal the 065 goldens for a
target file with no `run.harness`. Add `[run.harness] default = "claude"` to the fixture: tag
unchanged.

## 3. Refusals on the host (US2, SC-002)

In a scratch copy of the target, set each case and run `scripts/autonomous console --target <copy>`:

| `.autonomous.toml` edit | Expected |
|---|---|
| `[run.harness]` `plan = "cursor"` | exit 2, `run.harness.plan: is not one of claude` |
| `default = "cursor"` | exit 2, names `run.harness.default` |
| `init = "claude"` | exit 2, `is not routable` |
| `[run.models]` `plan = "gpt-5"` | exit 2, `run.models.plan: must be one of opus, sonnet` (Claude keeps its 065 text; another harness reads `is not accepted by harness <name> (<rule>)`) |
| all of the above | one block, every line, closing line |

Then `docker ps -a; docker volume ls; docker network ls` show nothing new.

## 4. Real run, Claude only (regression)

Start the console on LedgerLite with `[run.harness] default = "claude"`, run the backlog's first
feature. Expected: done; Run Detail shows `Claude Code` on each attempt; Configuration shows each
route with source `file`; PR body has no harnesses note.

## 5. Init flags

```bash
scripts/autonomous init --target <repo-without-file> --harness cursor     # exit 2, no docker call
scripts/autonomous init --target <repo-without-file> --model gpt-5        # exit 2
scripts/autonomous init --target <repo-without-file> --harness claude     # same flow as 062
```

## 6. Smoke

```bash
scripts/container-smoke.sh harness-routing
```

Expected: catalog loads in the release (`bin/autonomous rpc 'Autonomous.HarnessCatalog.names()'`
→ `["claude"]`); readiness refusal with credentials masked away.
