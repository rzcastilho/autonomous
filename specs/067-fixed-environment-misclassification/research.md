# Research: 067 — fixed-environment misclassification

All Technical Context unknowns resolved below. Sources are the current code (paths cited) and the
063/054/055/066 contracts.

## R1. Where the capability facts come from (FR-005, FR-006)

- **Decision**: Two inputs, both already in the orchestrator.
  1. *Which* capabilities are on: `DeclaredEnvironment.current/0` →
     `%DeclaredEnvironment.Capabilities{web, desktop, android, docker}` (feature 054/055 JSON v1,
     captured at boot from `AUTONOMOUS_DECLARED_ENV`). `{:error, _}` (host run, unset, malformed) and
     an all-off struct (pre-055 image, no table) both mean "no capability note".
  2. *Where* each lives: a new pure module `Autonomous.Capability` holding, per capability, the image
     variables and `PATH` suffix the recipe registry `scripts/capabilities.py` (`REGISTRY`) emits, plus
     the alias list (R4). The values are guarded equal to the registry by a new parity test that runs
     a new read-only subcommand `python3 -I scripts/capabilities.py registry` (JSON:
     `{name: {"variables": [[VAR, value], …], "path_suffix": str|null}}`) and compares.
- **Rationale**: The registry stays the single source (055); the Elixir copy cannot drift silently
  (same pattern as `run_defaults_parity_test`, `init_schema_parity_test`, `harness_catalog_parity_test`).
  No image rebuild and no declared-environment JSON version change, so every 055–066 image gets the
  note after an orchestrator upgrade and a container restart, and FR-012 (no store change) holds.
- **Alternatives considered**:
  - *Add `variables` per capability to the declared-environment JSON* (`target_image.py --declared-out`):
    exact image truth, but 055–066 images carry no such field, so the incident's own target would get a
    note without locations until rebuilt; it also changes contract v1 of 054 and `DeclaredEnvironment`'s
    strict decoder. Rejected.
  - *Generated `priv/capabilities.json` committed from the registry*: still needs a staleness guard
    (the same parity test), and adds a build step. Rejected as strictly more moving parts.
  - *Read env vars at runtime (`System.get_env("PLAYWRIGHT_BROWSERS_PATH")`)*: would describe the
    orchestrator container, but `config/runtime.exs`/entrypoint ordering and volume overlays make it a
    second, unguarded source; and 052/066 forbid inferring from anything but the declared data. Rejected.

## R2. What the session is told (FR-001–FR-004, FR-006–FR-008)

- **Decision**: Two prompt blocks.
  - `priv/prompts/fixed_environment.md` (unconditional, same three session kinds as 063) is rewritten:
    defines "the environment" as system packages, toolchains and declared capabilities; adds a
    "Project dependencies" bullet (install from the committed manifest/lockfile into the worktree is
    ordinary build work and never a missing dependency; a new package is allowed only if recorded in the
    manifest and lockfile committed on the feature branch); adds "name the system dependency, not the
    project package, when a project install fails on an absent system library/toolchain"; extends the
    resume rule to "check at the location the Capabilities note gives". All 063 prohibitions stay
    verbatim.
  - New `priv/prompts/capabilities.md` header + generated bullets (`CapabilityNote.render/1`, pure),
    appended right after the fixed-environment note and before the container-engine note, only when at
    least one capability is on. Per capability: what is present and the advertised variables (from
    `Autonomous.Capability`); `web` adds "automatic browser download is off
    (`PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1`); the project's Playwright package must pin exactly <version>";
    `android` names `ANDROID_HOME`/`ANDROID_SDK_ROOT`/`ANDROID_AVD_HOME` and the `PATH` directories;
    `desktop` names the virtual display stack; `docker` says the client is installed and the engine is
    reached through `DOCKER_HOST` — usage rules stay only in the container-engine note (FR-007). A closing
    line: "a capability not listed here is not in this image; name it in `## NEEDS HUMAN` with the
    `.autonomous.toml` key that adds it (`image.capabilities.<name>`)" (Story 2 §5).
- **Rationale**: The fixed-environment note must change everywhere (spec FR-011 exempts it); the
  capability note must be absent when nothing is declared so a no-capability prompt equals today's prompt
  plus only the FR-001–003 wording. Keeping docker usage rules in one place satisfies FR-007.
- **Alternatives considered**: Folding capability text into `fixed_environment.md` with conditionals —
  rejected: the pack loader has no conditionals and 066's `PromptText` placeholders are for tool words,
  not data. Repeating engine rules in the docker bullet — rejected by FR-007.

## R3. Option plumbing in `PhaseRequest`

- **Decision**: New option `:capabilities` on `build/3` and `build_remediation/3`, default
  `Keyword.get_lazy(opts, :capabilities, &Capability.declared/0)` where `Capability.declared/0` is the
  single edge read (`DeclaredEnvironment.current/0` → struct, or `nil` on error). `append_capabilities/3`
  scoped `phase in [:implement, :converge, :remediation]`, mirroring `append_fixed_environment/2`.
- **Rationale**: Same shape as the 046 `:container_engine` option (tests pass the value, production
  reads lazily). In the test suite `:declared_environment` app env is unset → `nil` → no note → every
  existing `phase_request_test`/`implement_prompt_test` expectation unchanged except where it asserts the
  fixed-environment text.
- **Alternatives considered**: Reading inside `CapabilityNote` — rejected, breaks the pure core.

## R4. Alias matching (FR-009, edge "loose names")

- **Decision**: Fixed per-capability alias list in `Autonomous.Capability.aliases/1`, documented in
  `contracts/declared-capability-escalation.md` and `docs/runbook.md`. Normalisation of a listed name
  before comparison: trim, downcase, strip one trailing `@<version>` (not a leading scope `@`), strip a
  trailing ` browsers`/` sdk` suffix is **not** done — multi-word aliases are listed explicitly. Exact
  set membership, no fuzzy matching.

  | capability | aliases |
  |-----------|---------|
  | `web` | `playwright`, `@playwright/test`, `playwright-core`, `playwright browsers`, `ms-playwright`, `chromium`, `chrome`, `google-chrome`, `firefox`, `webkit`, `browsers`, `playwright_browsers_path` |
  | `desktop` | `xvfb`, `xvfb-run`, `x11`, `x server`, `virtual display`, `display`, `novnc`, `x11vnc`, `vnc`, `xdotool` |
  | `android` | `android`, `android sdk`, `android-sdk`, `android_home`, `android_sdk_root`, `adb`, `emulator`, `android emulator`, `sdkmanager`, `avdmanager`, `platform-tools`, `cmdline-tools` |
  | `docker` | `docker`, `docker compose`, `docker-compose`, `compose`, `docker buildx`, `buildx`, `docker engine`, `container engine`, `dockerd`, `docker_host` |
- **Rationale**: The spec demands a fixed documented list; downcase + version strip covers the incident
  (`playwright`) and the obvious variants (`@playwright/test@1.65.2`) without guessing.
- **Version mismatch edge** (spec: a real mismatch is not a contradiction): two deterministic rules keep
  it out of the annotation. (a) A `web` alias carrying `@<version>` matches only when that version equals
  the declared one (`playwright@1.66.0` with 1.65.2 declared → no match). (b) The capability note tells
  the session to name a version mismatch as the key `image.capabilities.web.playwright` (both versions in
  the bullet text), which is not an alias. A session that ignores (b) and writes a bare `playwright`
  still gets the annotation — accepted: it is informational, the operator reads the bullet text, and the
  behaviour is 063's either way (FR-009).

## R5. Escalation reason shape (FR-009, FR-009a, FR-010, FR-012)

- **Decision**: Classify once, in `NeedsHuman.Scan` (edge), with a pure helper:
  `NeedsHuman.Scan.classify(worktree, feature, capabilities)` returns `nil` or
  `%{missing_dependencies: names}` plus `declared_capabilities: [{name, capability}]` **only when
  non-empty**. Every escalation site builds the reason through one pure function
  `NeedsHuman.missing_dependencies_reason(signals)`:
  - no matches → `{:needs_human, {:missing_dependencies, names}}` (byte-identical to 063);
  - matches → `{:needs_human, {:missing_dependencies, names, [declared_capabilities: [{name, cap}]]}}`.
  Sites switched to the helper: `Pipeline.next/3`, `Chunking.next/2` row M, `ChunkRunner`
  (`maybe_put_missing_dependencies` copies the key), `AnalyzeRunner.remediate_then_reanalyze/3`,
  `FeatureRunner.remediation_terminal/1`. The four Scan call sites
  (`RunFeaturePhase.classify_after_drift`, `RunRemediation`, `RunAutoRemediation`) call `classify/3`
  with `Capability.declared/0`; `spec_has_needs_human?/2` keeps `missing_dependencies/2`.
- **Rationale**: FR-010 byte-for-byte falls out of keeping the 2-tuple when the annotation is empty; the
  reason field already holds arbitrary terms (Mnesia, `Export.safe_term/1`, `CredentialMask` recursion),
  so no schema change (FR-012). Saving at classification (FR-009a) means later declared-env changes never
  alter a stored escalation. A keyword third element leaves room without another shape change.
- **Alternatives considered**: A new store field — forbidden by FR-012. Recomputing at render — forbidden
  by FR-009a. A map as third element — equivalent; keyword chosen so `RunSettingsView.format_value/1`
  output stays readable in any generic fallback.

## R6. Surfaces (FR-009, SC-005, Principle VII)

- **Decision**:
  - `Report.format_reason/1` gains a clause for the 3-tuple:
    `needs human — missing dependencies: playwright, ffmpeg (declared capability: playwright → web)`.
    The 2-tuple clauses are untouched.
  - `RunDetailLive.format_legacy_reason/1` delegates the 3-tuple to `Report` too.
  - `EscalationsLive`: when the divert reason carries the annotation, a `data-declared-capabilities`
    line under the reason (`declared capability: <name> → image.capabilities.<cap>`) rendered by a pure
    `Web.DeclaredCapabilityView.lines/1`; mono for names/keys (Principle VII). Unannotated reasons render
    exactly as today.
  - Run report (`Report`) reads the same saved term.
- **Rationale**: One renderer, read-only on the saved term (FR-009a). Escalations shows the contradiction
  at a glance (SC-005) without touching 063's output.

## R7. Constitution bump (FR-013)

- **Decision**: 18.1.0 → **18.2.0** (MINOR, materially expanded guidance). Principle III's "a session's
  environment is fixed" bullet defines the environment as system packages, toolchains and declared
  capabilities, and states that installing the project's own declared dependencies into the worktree from
  its committed manifest/lockfile is not an environment change. Principle VII: no text change needed (the
  annotation is ordinary "show the receipt"); Principle V untouched. Sync Impact Report prepended.
- **Rationale**: Nothing removed or made stricter; one permission made explicit → MINOR per Governance.

## R8. Docs (FR-014)

- **Decision**: `docs/runbook.md` gains "Missing-dependency escalation that names a declared capability":
  how to read the annotation, check the image (`printenv PLAYWRIGHT_BROWSERS_PATH` in `scripts/autonomous
  shell`), and resume with `resume/2` (optionally `:prompt`), versus a real one (edit `.autonomous.toml`,
  restart, `continue_run/1`). `docs/enforcement.md` updated where it restates the fixed-environment rule.
  `CLAUDE.md` gains a short 067 section.
