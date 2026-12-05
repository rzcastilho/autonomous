# Quickstart: Run defaults in the target file

Validation scenarios for spec 059. Contracts: [target-file-run](contracts/target-file-run.md),
[run-defaults-json](contracts/run-defaults-json.md), [store-schema-v11](contracts/store-schema-v11.md),
[console-sources](contracts/console-sources.md).

## Prerequisites

- `mise exec -- mix compile` clean (warnings are errors).
- `python3 >= 3.11` on the host.
- A target checkout `$T` with a valid `.autonomous.toml` (spec 052).

## 1. Hermetic suite (default)

```bash
mise exec -- mix test test/autonomous/target_file_py_test.exs \
  test/autonomous/run_defaults_test.exs \
  test/autonomous/run_defaults_parity_test.exs \
  test/autonomous/setting_source_test.exs \
  test/autonomous/run_context_test.exs \
  test/autonomous/store/migrations_test.exs \
  test/autonomous/container_target_file_cli_test.exs \
  test/autonomous/container_target_image_cli_test.exs \
  test/autonomous/session_env_inheritance_test.exs
mise exec -- mix test
```

Expected: all green; the parity test covers every key in `RunDefaults.keys/0`.

## 2. Invalid value refused on the host (US3)

```bash
printf '\n[run.models]\ndeploy = "opus"\n[run.analyze]\nauto_remediation_attempt_limit = 0\n' >> $T/.autonomous.toml
scripts/autonomous console --target $T; echo "exit=$?"
```

Expected: exit 2; one block naming `run.models.deploy` and
`run.analyze.auto_remediation_attempt_limit`; closing line `nothing was started…`; `docker ps -a`,
`docker volume ls`, `docker network ls` unchanged; no new image.

## 3. File value applies, source shown (US1, US4)

Set only `[run.models] implement = "opus"` and `[run.analyze] auto_remediation_threshold = "critical"`.
Start `console`, open Configuration: `implement` shows `opus` · `file`;
`run.analyze.auto_remediation_threshold` shows `critical` · `file`; everything else `default`.
Start a run with no options; Run Detail shows threshold `critical` · `file`; the implement
conversation header shows model `opus`.

## 4. Precedence (US2)

```elixir
Autonomous.run(auto_remediation_threshold: :high)   # Run Detail: high · run option
```

Park the run (a failing feature), edit the file to `"medium"`, `scripts/autonomous stop`, start
again, `Autonomous.continue_run(run_id)`: Run Detail shows `high` · `recorded`.

Live edit: Configuration → set `implement` to `sonnet` → chip `live edit`; next session uses `sonnet`.

## 5. Retired variable (US5)

```bash
AUTONOMOUS_PLAN_STACK=x mise exec -- iex -S mix
```

Expected: boot raises naming `AUTONOMOUS_PLAN_STACK` and `run.plan_stack`.

## 6. Image reused (US6)

Start once, note the tag (`autonomous-target-<segment>:<hash16>`), change only `[run]`, `stop`, start
again: same tag, no `building` line.

## 7. No `[run]` (FR-010, SC-006)

Remove `[run]`; `StubDocker` argv for `console` equals the 058 recording
(`container_target_file_cli_test`); Configuration shows every row `default`.
