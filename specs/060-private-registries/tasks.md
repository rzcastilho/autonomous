---

description: "Task list for 060 private registries"
---

# Tasks: Private registries

**Input**: Design documents from `/specs/060-private-registries/`

**Prerequisites**: plan.md, spec.md, research.md (R1–R10), data-model.md, contracts/ (`target-file-registry.md`, `wrapper-cli.md`, `target-image-registry.md`, `declared-environment.md`, `session-env-and-mask.md`), quickstart.md

**Tests**: Included. The plan names the test files and the spec requires guard tests (FR-015, SC-002, SC-003, SC-004, SC-005, SC-007).

**Organization**: By user story. Run every Elixir command through `mise exec -- mix …` (warnings are errors). Prefix git with `rtk`. Registry-token values never appear in a test assertion message, fixture file or log: use fixed throwaway strings of ≥ 8 characters set only in the test's env.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: different files, no dependency on an incomplete task
- **[Story]**: US1..US5 from spec.md

Field-constraint citations use [data-model.md](data-model.md) `Registry declaration.<key>`.

## Phase 1: Setup

**Purpose**: Confirm the stacked base is green before changing it.

- [X] T001 Run `mise exec -- mix compile` and `mise exec -- mix test test/autonomous/target_file_py_test.exs test/autonomous/target_image_py_test.exs test/autonomous/container_target_file_cli_test.exs test/autonomous/credential_mask_test.exs` on branch `060-private-registries` to record the green baseline (no file change)

---

## Phase 2: Foundational (blocking prerequisites)

**Purpose**: The token-variable derivation (Python and Elixir) and the table's slot in the validator. Every story needs these.

**⚠️ CRITICAL**: No user story work starts until this phase is complete.

- [X] T002 [P] Create `lib/autonomous/registry_tokens.ex` (pure): `prefix/0` = `"AUTONOMOUS_REGISTRY_TOKEN_"`, `variable/1` (name upper-cased, `-` → `_`), `pairs/1` (env map → `[{var, value}]` for prefixed variables whose value is ≥ 8 characters) per `contracts/session-env-and-mask.md`
- [X] T003 [P] Unit tests for `RegistryTokens` (prefix, `variable/1` incl. digits and hyphens, `pairs/1` drops short/empty values and non-prefixed names, no function reads the OS env) in `test/autonomous/registry_tokens_test.exs`
- [X] T004 [P] In `scripts/target_file.py` add `"registry"` to `TOP_KEYS` and define `registry_variable(name)` (same derivation as T002, importable by `target_image.py`) plus the registry constants (`REGISTRY_KEYS`, minimum token length 8); reuse `volumes.NAME_RE`/`NAME_MAX` per research R2
- [X] T032 [P] Amend `.specify/memory/constitution.md` to **13.0.0** (MAJOR) before any build-secret or session-delivery code lands (12.0.1 limit (5) says declared commands run "with no credential"): Principle III limit (5) allows a declared registry's token as a per-step build secret verified absent from every layer; new limit (8) defines `[[registry]]` (a **package** registry, distinct from the image registry of 049; no credential in the file; tokens only from host `AUTONOMOUS_REGISTRY_TOKEN_<NAME>`; delivered to agent services and every session; never the engine sidecar; masked wherever recorded; apart from the agent CLI's own authentication, the only credential class a session receives); update the version line and sync-impact header (research R10)

**Checkpoint**: `registry` is a known top-level key; both derivations exist; constitution 13.0.0 permits the build secret and session delivery.

---

## Phase 3: User Story 1 - Declare a registry without declaring its secret (Priority: P1) 🎯 MVP

**Goal**: `[[registry]]` validates in the one violation block; a credential key or userinfo `url` is refused.

**Independent Test**: A valid entry validates; `token = "x"` and `url = "https://u:p@h/"` are each refused naming their entry and key.

- [X] T005 [US1] Implement `validate_registries()` in `scripts/target_file.py` per `contracts/target-file-registry.md`: `registry` must be an array of tables; keys limited to `name`, `ecosystem`, `url`, `scope` (anything else is `unknown key`, covering `token`/`token_env`); `name` and `ecosystem` per data-model.md `Registry declaration.name` and `Registry declaration.ecosystem` (uniqueness error on the later entry); `url` per data-model.md `Registry declaration.url` (absolute http/https with host, no userinfo, reason never echoes the userinfo); `scope` per data-model.md `Registry declaration.scope`; violation keys `registry[n].<key>` (1-based) join the existing single block after the `[run]` violations; no `registry` key ⇒ output byte-identical to 059
- [X] T006 [US1] Extend `test/autonomous/target_file_py_test.exs` for `[[registry]]` validation: valid entry with and without `scope`, unknown `token`/`token_env`, duplicate and malformed `name`, malformed `ecosystem`, userinfo `url` (`user@`, `user:pass@`; query/fragment allowed; userinfo not echoed), missing and wrong-type keys, `registry` not an array of tables, all violations in one block with the existing closing line, no-table output identical to 059
- [X] T007 [P] [US1] Add the Python/Elixir derivation parity case in `test/autonomous/registry_tokens_test.exs`: run `target_file.registry_variable` through `python3` for a list of names and assert equality with `RegistryTokens.variable/1`

**Checkpoint**: US1 independently testable — the file accepts or refuses registry declarations; nothing else changes.

---

## Phase 4: User Story 2 - A missing token refuses the start before any build (Priority: P1)

**Goal**: A declared registry whose host variable is unset, empty or shorter than 8 characters refuses the start with exit 85, naming every such variable, before anything exists.

**Independent Test**: Declare `internal-npm`, leave its variable unset, start: exit 85 naming the variable, `StubDocker` records no call.

- [X] T008 [US2] Add the `registries --repo <target>` subcommand to `scripts/target_file.py` (no `--write-overlay` yet): validate like `check` (violations → stderr block, exit 2, no drift warnings), then for each registry in file order read `AUTONOMOUS_REGISTRY_TOKEN_<NAME>` from the process env; collect unset/empty and `< 8` characters; one stderr block per `contracts/target-file-registry.md` and exit **85** with the exact closing line `autonomous: nothing was started; set the variables on the host and retry`; success prints one variable name per line (nothing when none); never prints a value; undeclared `AUTONOMOUS_REGISTRY_TOKEN_*` variables are not read
- [X] T009 [US2] In `scripts/autonomous` `target_file_check`, after `check` and `run-defaults`, add `tf_registries="$(python3 "$root/scripts/target_file.py" registries --repo "$target")" || exit $?` as the step's last call (before `capabilities_apply`, `require_image`, pull and identity lookup); only `shell|console|release` reach it; document exit 85 in the script's usage/exit-code text; reword the 049 comment above `published_identity_check` ("never reads, writes, mounts or passes registry credentials") to say **image** registry credentials, and add one line that package-registry tokens (`AUTONOMOUS_REGISTRY_TOKEN_*`, feature 060) are read at step 5 and passed by name only
- [X] T010 [US2] Extend `test/autonomous/target_file_py_test.exs` for `registries`: unset, empty and 7-character values each refused; several problems in one block in declaration order; value never in stdout/stderr; success output (names, file order; empty without registries); invalid file exits 2 not 85; undeclared registry variable ignored
- [X] T011 [P] [US2] Extend `test/autonomous/container_target_file_cli_test.exs`: exit 85 with `StubDocker` seeing no docker call (no pull, identity container, image, container, network, volume); proceeds when every variable is set (≥ 8); no registry ⇒ no registry read and argv equal to the 059 recording; `build|stop|port|viewer|remote|rpc|test` never read registry variables (FR-015, SC-002, SC-007)

**Checkpoint**: US1 + US2 — a declared registry gates the start on the host environment.

---

## Phase 5: User Story 3 - Build a target image that installs from a private registry (Priority: P1)

**Goal**: Manager and setup steps read the token as `AUTONOMOUS_REGISTRY_TOKEN_<NAME>` for that step only; the token is in no layer and no build output.

**Independent Test**: A manager `run` installing from the registry builds; `docker save` finds no token; a failing build's tail and log are masked.

- [X] T012 [US3] In `scripts/target_image.py` add `Plan.registries = [(name, variable)]` (file order, via `target_file.registry_variable`), kept out of `Plan.inputs`, generator version `G` and labels; with ≥ 1 registry, every manager `install`/`run` and every `setup` `RUN` gets one `--mount=type=secret,id=<name>,required=true` per registry and the exec-form script prefix `<prelude>\n` exporting each `AUTONOMOUS_REGISTRY_TOKEN_<NAME>="$(cat /run/secrets/<name>)"`; capability recipes, `packages:`, `COPY`, permissions steps and the agent CLI check get no mount or prelude; step labels/ordinals/`step …` lines unchanged (`contracts/target-image-registry.md` Dockerfile)
- [X] T013 [US3] In `scripts/target_image.py` add `--secret id=<name>,env=<VAR>` (per registry, file order, before `-t`) to the `docker build` argv when ≥ 1 registry; values come from the inherited environment, never argv; no other new flag; no registry ⇒ argv byte-identical to 059
- [X] T014 [US3] In `scripts/target_image.py` `run_build`, mask each output line before it is written to `build.log` and fed to the `BuildTracker`: replace every declared token value (read from the env, longest first, ≥ 8 chars) with `[masked:AUTONOMOUS_REGISTRY_TOKEN_<NAME>]`; the failure tail and permission-miss parsing read the masked log only (FR-008, research R6)
- [X] T015 [US3] In `scripts/target_image.py` add the post-build `registry token check` (successful build with ≥ 1 registry only, never on reuse): stream `docker save <tag>` into `tarfile`, scan every regular member of every layer for each token value (chunked, overlap = longest token − 1); on a hit run `docker image rm <tag>`, remove `declared.json`, print the failure block of `contracts/target-image-registry.md` naming the layer path and never the value, exit **84**; older images untouched
- [X] T016 [US3] Extend `test/autonomous/target_image_py_test.exs`: narrow the existing "no `--secret`" guard to the one allowed form (`--secret id=<name>,env=<VAR>`, still no `--ssh`, `--build-arg`, `--build-context`, `--network`, `--mount`, `-v` in argv); mounts and prelude only on manager/setup RUNs; argv per registry in file order; no registry ⇒ Dockerfile, argv and declared JSON byte-identical to a 059 fixture
- [X] T017 [US3] Extend `test/autonomous/target_image_py_test.exs` with fake-docker cases: a build that echoes the token ⇒ `build.log` and stderr hold only `[masked:…]`; a failing build's 40-line tail is masked; a fake `docker save` stream containing the token ⇒ exit 84, `image rm` called, value absent from every output; a clean stream ⇒ normal success path; reuse path ⇒ no `docker save` call

**Checkpoint**: US1–US3 — a private-registry target builds with no token at rest.

---

## Phase 6: User Story 4 - Sessions can install dependencies from the registry (Priority: P2)

**Goal**: Every agent session inherits the tokens; the mask covers them in conversation files, transcripts, the store and the console; no other service except agent services gets them.

**Independent Test**: A session printing its environment has the variable; the recorded conversation, transcript and store show `[masked:AUTONOMOUS_REGISTRY_TOKEN_<NAME>]`.

- [X] T018 [US4] In `lib/autonomous/credential_mask.ex` make `pairs/0` append `RegistryTokens.pairs(System.get_env())` before the existing dedupe/sort (`pairs/1` with explicit `env_fun` unchanged) and add a tuple clause to `mask/2` that recurses element-wise (failure reasons are tuples)
- [X] T019 [US4] In `lib/autonomous/store/writer.ex` mask at one edge: add a private write helper that passes every record through `CredentialMask.mask/2` (pairs read once per call via `CredentialMask.pairs/0`; tuple clause from T018) and route **every** `Mnesia.write` in the module through it, so attempts, remediation attempts, transcripts (`write_transcript/2`), escalations, terminal reasons (`record_feature_terminal`, incl. `session_died` excerpts), clarify rounds (`record_feature_awaiting`, `answer_round/3`, `close_round/3`), checkpoints and park reasons are all masked before write; ids, atoms and numbers pass through unchanged; no schema change (stays v11)
- [X] T020 [P] [US4] Extend `test/autonomous/credential_mask_test.exs`: registry pairs included in `pairs/0`; values < 8 chars skipped; longest-first masking; tuple input masked recursively; existing cases unchanged
- [X] T021 [P] [US4] Add Writer masking tests in `test/autonomous/store/writer_test.exs`: a registry token in a transcript body, an attempt reason/excerpt, an escalation text, a terminal reason (`{:session_died, phase, excerpt}`) and a clarify round question/answer is stored as `[masked:…]`; a value with no registry variable set is stored unchanged; a guard that no `Mnesia.write` in `writer.ex` bypasses the masking helper
- [X] T022 [P] [US4] Extend `test/autonomous/session_env_inheritance_test.exs`: a registry token in the VM env reaches every request builder's inherited env unchanged; no builder sets, filters or overrides it; `AUTONOMOUS_DECLARED_ENV`, `AUTONOMOUS_RUN_DEFAULTS` and the publishing variables stay uninherited; with no registry the env is byte-identical to 059 (FR-011, FR-015)
- [X] T023 [US4] Add `--write-overlay <path>` to the `registries` subcommand in `scripts/target_file.py` (only after success and only with ≥ 1 registry): atomic write (temp + rename), file 0600, parent 0700, JSON `{"services":{"dev"|"console"|"release":{"environment":{"<VAR>":null}}}}` — names only, never a value, never `engine`
- [X] T024 [US4] In `scripts/autonomous` add step 8a `registries_apply` after `target_image_ensure`: only when `tf_registries` is non-empty, call `target_file.py registries --repo "$target" --write-overlay "$state_root/registries/$segment/applied.compose.json"`, append `-f <that path>` to `compose_files`, print one `say "registries <names joined by ', '>"` line (names only); no registry ⇒ no call, overlay or line; `stop` neither reads nor removes the overlay; `config/runtime.exs` is not changed
- [X] T025 [US4] Extend `test/autonomous/target_file_py_test.exs` for `--write-overlay` (names only, null values, services `dev`/`console`/`release` and no `engine`, modes 0600/0700, no file without registries, no file on failure) and `test/autonomous/container_target_image_cli_test.exs` (overlay file in the compose files for `shell|console|release`, absent without registries with argv byte-identical to 059 via `StubDocker`, no token in any recorded argv or env line)

**Checkpoint**: US1–US4 — sessions can install from the registry and nothing records the token in clear.

---

## Phase 7: User Story 5 - Tokens stay out of everything else (Priority: P2)

**Goal**: The sidecar holds no token; Configuration shows only name, ecosystem and URL; a registry-only edit reuses the image.

**Independent Test**: With `docker = true` and a registry, the sidecar env has no token; Configuration lists `name`, ecosystem and URL; a `url`-only edit keeps the tag.

- [X] T026 [US5] In `scripts/target_image.py` `declared_environment(plan)` add `"registries": [{"name","ecosystem","url"}]` (file order) only when ≥ 1 registry — never `scope`, a variable name or a value; the file is rewritten on reuse too (FR-017, `contracts/declared-environment.md`)
- [X] T027 [P] [US5] In `lib/autonomous/declared_environment.ex` add the `Registry` struct and `registries` decode: absent ⇒ `[]`, list of objects with string `name`/`ecosystem`/`url` ⇒ decoded in order, anything else ⇒ `{:error, "missing or malformed registries"}`, extra entry keys ignored
- [X] T028 [US5] In `lib/autonomous/web/declared_environment_view.ex` add the `registries` rows (name, ecosystem, URL masked through `CredentialMask.mask/2`; `no registries declared` when empty), then render the `dd[data-declared-env-registries]` entry (with `div[data-declared-env-registry={name}]` per registry and `data-declared-env-registries-none` when empty) after `capabilities` in `lib/autonomous/web/live/config_live.ex`; existing classes only — no new CSS rule, token, literal, inline style or `inspect/1`
- [X] T029 [P] [US5] Extend `test/autonomous/declared_environment_test.exs` (absent, valid, malformed, extra keys) and `test/autonomous/web/declared_environment_view_test.exs` (rows, URL masking, empty state, no scope/variable/value anywhere)
- [X] T030 [P] [US5] Extend `test/autonomous/web/config_live_declared_env_test.exs` (registries row markup per registry, none-state, no token or variable value on the page) and run `test/autonomous/design_contract_test.exs`
- [X] T031 [US5] Extend `test/autonomous/target_image_py_test.exs`: tag and labels identical with and without a `[[registry]]` table and after a registry-only edit (FR-009, SC-006); declared JSON carries `registries` without `scope` only when declared; extend `test/autonomous/container_target_image_cli_test.exs`: with `capabilities.docker` the engine compose files carry no overlay and no recorded engine env holds a registry variable (FR-010, SC-005)

**Checkpoint**: All five stories independently functional.

---

## Phase 8: Polish & Cross-Cutting Concerns

**Purpose**: Constitution, docs, the real-container smoke and the full gate.

- [X] T033 [P] Add the `registries` step to `scripts/container-smoke.sh` per `quickstart.md` §3–5 (token-checking throwaway registry, success build with masked log and 0 layer hits, `.npmrc` leak ⇒ exit 84 and image absent, failing-after-echo build masked, sidecar env 0 tokens, session env via `rpc`); reuse the shared `rpc_val` helper; document it in the script's usage list
- [X] T034 [P] Update `docs/runbook.md` (declaring a package registry, the variable derivation, exit 85 and 84-`registry token check` fixes, "reference the variable, never write its value", session delivery and masking, and the known limit: a token a session writes into a worktree file is committed and pushed undetected — no pre-push scan in this slice), `docs/container.md` (start-order step 5/8a, overlay, build secrets; package-registry tokens vs the 049 image-registry login) and `docs/enforcement.md` (limits (5)/(8); apart from the agent CLI's own authentication, the only credential class sessions receive)
- [X] T035 Add a "Private registries (feature 060)" section to `CLAUDE.md` in the style of features 053–059 (table, exit 85/84, build secrets, overlay, mask/Writer edge, tests, smoke, constitution 13.0.0, schema stays v11), reword the 049 section's "never reads or passes registry credentials" to **image** registry credentials, and update the intro's phase/feature references where needed
- [X] T036 Run `mise exec -- mix format --check-formatted`, `mise exec -- mix compile`, `mise exec -- mix test` (full suite, warnings as errors) and walk `quickstart.md` §1–2 and §5; fix anything red
- [ ] T037 Run `scripts/container-smoke.sh registries` by hand (needs Docker; not in the suite) and record the result in the PR description

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (1)** → **Foundational (2)** → user stories → **Polish (8)**. T032 (constitution 13.0.0) is foundational: it lands before T012–T015 and T023–T024.
- **US1 (3)**: after Phase 2. MVP.
- **US2 (4)**: after US1 (`registries` reuses `validate_registries`).
- **US3 (5)**: after Phase 2; independent of US1/US2 in code (`target_image.py` only) but its tests assume `registry_variable` (T004). Best done after US2 so a real start path exists.
- **US4 (6)**: T018–T022 after Phase 2 (independent of US1–US3); T023 after T008; T024 after T023 and T009; T025 after T023–T024.
- **US5 (7)**: T026 after T012; T027–T030 after T026 (T027 independent of T026 in code); T031 after T012 and T024.
- **Polish (8)**: after the stories it documents; T036 last but one, T037 last.

### Same-file ordering

- `scripts/target_file.py`: T004 → T005 → T008 → T023.
- `scripts/target_image.py`: T012 → T013 → T014 → T015 → T026.
- `scripts/autonomous`: T009 → T024.
- `test/autonomous/target_file_py_test.exs`: T006 → T010 → T025.
- `test/autonomous/target_image_py_test.exs`: T016 → T017 → T031.
- `test/autonomous/container_target_image_cli_test.exs`: T025 → T031.
- `test/autonomous/registry_tokens_test.exs`: T003 → T007.

### Parallel Opportunities

- Phase 2: T002, T003, T004, T032 (T003 after T002 compiles).
- After US1: US3 (`target_image.py`) and US4's Elixir work (T018–T022) run in parallel with US2's wrapper work.
- US4: T020, T021, T022 together after T018/T019.
- US5: T027, T029, T030 together once T026 exists.
- Polish: T033, T034 together.

## Parallel Example: User Story 4

```bash
# After T018 and T019:
Task: "Extend credential_mask_test.exs for registry pairs and tuples"            # T020
Task: "Add Writer masking test under test/autonomous/store/"                      # T021
Task: "Extend session_env_inheritance_test.exs for registry token inheritance"    # T022
```

## Implementation Strategy

### MVP First (US1 + US2)

1. Phase 1–2, then US1 (declaration validates, secrets refused in the file).
2. US2 (start refused on missing token) — together they give a safe declaration + gate.
3. **Validate**: quickstart §1–2.

### Incremental Delivery

1. + US3 → a private-registry target builds with no token at rest (the feature's purpose; quickstart §3).
2. + US4 → sessions install and everything recorded is masked.
3. + US5 → sidecar, Configuration and image reuse guarantees.
4. Polish: docs, smoke, full gate (constitution 13.0.0 already landed in Phase 2).

## Notes

- [P] tasks = different files, no dependency on an incomplete task.
- Every task keeps FR-015/SC-007 in view: no registry ⇒ validator output, Dockerfile, argv, declared JSON and session env byte-identical to 059.
- No store schema change; no file written into a target; `config/runtime.exs` and `PhaseRequest` untouched.
- Commit after each task or logical group; prefix git with `rtk`.
