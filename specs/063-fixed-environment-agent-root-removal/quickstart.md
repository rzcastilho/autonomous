# Quickstart: validating feature 063

## Prerequisites

- `mise trust mise.toml` done; `mise exec -- mix deps.get`.
- Docker for the wrapper and smoke checks; a disposable target with a committed
  `.autonomous.toml` for the live scenario.

## 1. Default suite (hermetic)

```bash
mise exec -- mix compile          # warnings_as_errors
mise exec -- mix test
```

Focus files (new or changed; `environment_change_test` and `pr_text_test` are new):

```bash
mise exec -- mix test test/autonomous/needs_human_test.exs \
  test/autonomous/pipeline_test.exs test/autonomous/chunking_test.exs \
  test/autonomous/phase_request_test.exs test/autonomous/environment_change_test.exs \
  test/autonomous/pr_text_test.exs test/autonomous/report_test.exs \
  test/autonomous/container_build_options_test.exs test/autonomous/container_published_cli_test.exs \
  test/autonomous/web/config_live_test.exs
```

Expected: missing-dependency names parsed per contracts/missing-dependency.md §2; escalation
transitions per §5; prompts per contracts/session-prompt.md §3; PR note per
contracts/pr-environment-note.md §5; refusals per contracts/wrapper-agent-root.md §1.

## 2. Refusal (Story 4, SC-003)

```bash
scripts/autonomous build --agent-root; echo "exit=$?"
scripts/autonomous release --target ../ledgerlite --published edge --agent-root; echo "exit=$?"
```

Expected: `exit=2` both times, the one-line message naming `image.apt` and `image.setup`,
`docker ps -a` / `docker images` unchanged.

## 3. Image has no privilege escalation (SC-004)

```bash
scripts/autonomous build
docker run --rm --entrypoint sh autonomous-dev:local -c 'command -v sudo; ls /etc/sudoers.d 2>/dev/null'
scripts/container-smoke.sh sysdeps
```

Expected: no `sudo`, no `autonomous-agent-root` drop-in; smoke green.

## 4. Configuration page (Story 4 scenario 5)

Start a console, open `/config`: no "agent root" row.

## 5. Live missing dependency (Stories 1–2, SC-001, SC-002)

1. Target whose image lacks `libpq-dev` and a backlog feature whose task needs it
   (e.g. builds `psycopg` from source).
2. `scripts/autonomous release --target <repo>`; start the run.
3. Expected: the feature ends `:escalated`; report and Run Detail show
   `needs human — missing dependencies: libpq-dev`; the run is parked with `stopped_by` = that
   feature; `spec.md` in the kept worktree has the `## NEEDS HUMAN` section.
4. Add `libpq-dev` to `image.apt` in the checkout, `scripts/autonomous stop`, start again,
   `Autonomous.continue_run/1`.
5. Expected: the feature resumes at its checkpointed phase, the section is gone from `spec.md`,
   the feature reaches `:done`.

## 6. Environment-change note (Story 3, SC-005)

Run a feature whose task bumps a tool in `mise.toml` (declared as a manager file): the PR body
ends with the **Environment change** note naming `mise.toml`. A feature touching neither file:
no note.
