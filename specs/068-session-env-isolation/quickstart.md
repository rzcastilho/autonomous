# Quickstart: validating session environment isolation (068)

## 1. Default suite (host)

```bash
mise exec -- mix test test/autonomous/session_env_test.exs \
                      test/autonomous/session_env_isolation_test.exs \
                      test/autonomous/session_env_inheritance_test.exs \
                      test/autonomous/volumes_py_test.exs \
                      test/autonomous/target_file_py_test.exs
mise exec -- mix test
```

Expected results:

- `session_env_test`: the pure overlay. It removes every list name, keeps a declared
  value, keeps an empty declared string as an empty string, and keeps the disjointness
  invariants (data-model.md).
- `session_env_isolation_test`: the baseline holds `ROOTDIR`, `BINDIR`, `EMU` and
  `PROGNAME`, and no session kind receives a list name. With
  `declared_env: [{"MIX_ENV", "test"}]` every kind receives `MIX_ENV=test` (contract C1, C6).
- `session_env_inheritance_test`: unchanged expectations still pass (C2, SC-004).
- `volumes_py_test` / `target_file_py_test`: `MIX_ENV` is accepted in a manager and in a
  volume `env`. `RELEASE_COOKIE` and `PHX_SERVER` are still refused (C5).

Run the suite inside the dev image too (`scripts/autonomous test`). There the VM starts with
`MIX_ENV=test` (entrypoint `dev:test`), so the guard checks `MIX_ENV` as well (US1 scenario 4).

## 2. Proving the guard catches a regression (SC-005)

Temporarily make `SessionEnv.overlay/2` return `%{}`, then run
`mise exec -- mix test test/autonomous/session_env_isolation_test.exs`. It fails, and the
message names `ROOTDIR` (or `MIX_ENV` in the container) and the session kind. Revert the
change.

## 3. Live session, dev console (SC-001, SC-002)

1. Create a fixture Elixir target with `def cli, do: [preferred_envs: [precommit: :test]]`
   and a `precommit` alias that prints `Mix.env()`, plus a valid `.autonomous.toml` that
   doesn't declare `MIX_ENV`.
2. Run `scripts/autonomous console --target <fixture>`.
3. While a phase session runs, inside the container:

   ```bash
   pid=$(pgrep -f claude-agent-acp | head -1)
   tr '\0' '\n' < /proc/$pid/environ | grep -E '^(MIX_ENV|MIX_ARCHIVES|PHX_SERVER|ROOTDIR|BINDIR|EMU|PROGNAME|RELEASE_)' || echo "clean"
   ```

   Expected output: `clean`. The orchestrator VM still has `MIX_ENV=dev`. Check with
   `tr '\0' '\n' < /proc/$(pgrep -f beam.smp | head -1)/environ | grep MIX_ENV`.
4. The session's `mix precommit` prints `test`.

## 4. Live session, release (SC-002, FR-006)

Run the same `/proc/<pid>/environ` check under `scripts/autonomous release --target <fixture>`.
No `RELEASE_*` name is printed. Then run `scripts/autonomous rpc --target <fixture>
'Autonomous.status()'`. It still answers, because distribution and the cookie are unchanged.

## 5. Declared value wins (SC-003)

Add `env = { MIX_ENV = "test" }` to a manager in the fixture's `.autonomous.toml` and restart
the console. `target_file.py check` passes, and the agent process shows `MIX_ENV=test`, while
the VM still shows `MIX_ENV=dev`.
