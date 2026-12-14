# Quickstart: validating 067

Prerequisites: `mise trust mise.toml` done; `python3 >= 3.11`. Contracts: `contracts/session-prompt.md`,
`contracts/declared-capability-escalation.md`, `contracts/capability-registry-parity.md`.

## 1. Hermetic suite (default)

```bash
mise exec -- mix compile                       # warnings_as_errors
mise exec -- mix test test/autonomous/capability_test.exs \
                      test/autonomous/capability_note_test.exs \
                      test/autonomous/capability_registry_parity_test.exs \
                      test/autonomous/phase_request_test.exs \
                      test/autonomous/implement_prompt_test.exs \
                      test/autonomous/needs_human_test.exs \
                      test/autonomous/needs_human/scan_test.exs \
                      test/autonomous/pipeline_test.exs \
                      test/autonomous/report_test.exs
mise exec -- mix test                          # full suite: every 063 test unchanged (SC-004)
python3 -I scripts/capabilities.py registry    # JSON per contracts/capability-registry-parity.md §1
```

Expected:

- Prompt combinations: 16 capability sets → each prompt names exactly the ones on (SC-003); `nil`
  capabilities ⇒ no `## Capabilities` heading.
- `web` on + `- \`playwright\`` in `spec.md` ⇒ reason
  `{:needs_human, {:missing_dependencies, ["playwright"], [declared_capabilities: [{"playwright", :web}]]}}`,
  rendered `needs human — missing dependencies: playwright (declared capability: playwright → web)`.
- `web` off ⇒ 063's 2-tuple and string, byte-identical.

## 2. Console check (SC-005)

Run the console in the test env fixture (`mise exec -- iex -S mix phx.server` with a seeded store, as in
`escalations_live_test`), open `/escalations`: the annotated escalation shows a
`[data-declared-capabilities]` line `playwright → image.capabilities.web`; a 063 one shows none.

## 3. Incident replay (SC-001, manual, real harness)

Target: a fixture repo with `[image.capabilities] web = { playwright = "<v>" }`, an `e2e/` package whose
`package.json`/lockfile pin `@playwright/test` at `<v>`, no `node_modules` committed, and a backlog feature
whose task runs the e2e suite.

```bash
scripts/autonomous release --target <fixture>
scripts/autonomous rpc --target <fixture> 'Autonomous.run([])'
```

Expected: the implement chunk runs `npm ci` (or the project's equivalent) in `e2e/`, runs the browser
suite against `PLAYWRIGHT_BROWSERS_PATH`, and the feature reaches `:done` with no `## NEEDS HUMAN` in its
`spec.md`. Then remove `web` from the file, restart, re-run: the session names
`image.capabilities.web` (or playwright) in `## NEEDS HUMAN`, the feature escalates, and the reason has
no annotation (capability off).

## 4. Docs

`docs/runbook.md` section "Missing dependency that names a declared capability" exists and lists the
alias table; `.specify/memory/constitution.md` is 18.2.0 with a Sync Impact Report.
