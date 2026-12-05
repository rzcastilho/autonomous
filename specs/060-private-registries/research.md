# Research: Private registries

All Technical Context unknowns are resolved below. Each entry: Decision, Rationale, Alternatives.

## R1. Where the start refusal (FR-006) runs

**Decision**: In `target_file_check` (wrapper step 5), through a new `scripts/target_file.py registries
--repo <target>` subcommand called right after `check` and `run-defaults`. It validates the file like
`check`, then reads `AUTONOMOUS_REGISTRY_TOKEN_<NAME>` from its own (host) environment for each declared
registry. Any unset, empty or shorter-than-8 value is collected; one block names every such variable
and exits **85**. On success it prints one variable name per line on stdout (nothing when no registry).

**Rationale**: `target_file_check` runs before `require_image`, the published pull and the `--rm`
identity lookup container, so a refusal there creates nothing (FR-006, SC-002). The validator already
owns the file; reading three env vars there keeps the shell free of name derivation. A distinct exit
code lets tests and operators tell "file is invalid" (2) from "file is valid but the host is missing a
secret" (85).

**Alternatives**: Exit 2 for both — rejected, the two need different fixes and the closing line of the
violation block (`fix .autonomous.toml`) is wrong for a missing variable. Check in `target_image.py
ensure` — rejected, it runs after the identity container and only when a build is needed (Edge Case:
a reused image must still require the variable).

## R2. Token-variable derivation and name grammar

**Decision**: `name` reuses `volumes.NAME_RE` (`^[a-z0-9][a-z0-9-]*$`) and `NAME_MAX` (63), like
manager names. Variable = `AUTONOMOUS_REGISTRY_TOKEN_` + `name.upper().replace("-", "_")`. The same
derivation exists once in Python (`target_file.py`) and once in Elixir (`Autonomous.RegistryTokens.variable/1`),
held equal by a parity case in `registry_tokens_test`.

**Rationale**: Lowercase-only names make the upper-case map one-to-one; `-` → `_` is one-to-one because
`_` is not allowed in names (Edge Case "cannot collide"). Reusing the manager grammar keeps one slug rule
in the file.

**Alternatives**: Allow `_` in names — rejected, `a-b` and `a_b` would collide.

## R3. How the token reaches manager/setup steps (FR-007)

**Decision**: When at least one registry is declared, every manager `install`/`run` and every `setup`
`RUN` gets one `--mount=type=secret,id=<name>,required=true` per registry, and its exec-form script is
prefixed with a prelude that exports `AUTONOMOUS_REGISTRY_TOKEN_<NAME>="$(cat /run/secrets/<name>)"`.
The CLI side is `docker build --secret id=<name>,env=AUTONOMOUS_REGISTRY_TOKEN_<NAME>` (value read by the
docker client from the inherited host env; never on argv). Capability recipes, `apt`, the permissions
steps and the agent CLI check get no mount.

**Rationale**: The secret mount is a tmpfs present only for that `RUN`; nothing is committed. The
prelude makes the variable exist only inside that step's process (FR-007 "for the duration of that step
only"). File-based secret mounts work on every BuildKit-backed `docker build` (Docker ≥ 23 default)
without a `# syntax=` directive. The value never enters an instruction, so shell-special characters are
inert (Edge Case).

**Alternatives**: `--mount=type=secret,env=VAR` — rejected, needs Dockerfile frontend ≥ 1.10 (pull of a
frontend image or a recent engine); file mount + prelude works everywhere. `--build-arg` — rejected,
written to image history. Mount on every RUN — rejected, FR-007 says no other step sees it.

## R4. Image hash and generator version (FR-009, FR-015)

**Decision**: `[[registry]]` is not read into `Plan.inputs` (same as `[run]`, `[[volume]]`); `G` stays
`1`. With no registry the generated Dockerfile and the `docker build` argv are byte-identical to 059.

**Rationale**: FR-009/SC-006 require a registry-only edit to reuse the image; FR-015/SC-007 require no
change for targets without registries, which bumping `G` would break (every tag would change).

**Consequence**: Adding a registry to an already-built image reuses it; that image was built without
the token, which is fine (it built successfully). The start still requires the variable (Edge Case).

## R5. Keeping tokens out of layers (FR-008, SC-003)

**Decision**: After a successful build with ≥ 1 registry, `target_image.py` scans the new image:
`docker save <tag>` streamed into `tarfile`, every layer member's bytes searched for each token value
(overlap-safe chunked search). A hit removes the just-built image (`docker image rm <tag>`), prints the
failure block naming the step `registry token check` and the layer path (never the value), and exits
**84**. No scan on reuse and none without registries.

**Rationale**: The secret mount keeps the orchestrator from writing the token, but a manager command
can still persist it (`npm config set …` writes `~/.npmrc` into a layer). FR-008 is a MUST, so it is
verified, not hoped for. Removing the image is required: otherwise the next start reuses the leaking tag.
Scanning the saved image covers files deleted by a later step too, which an in-build `grep` cannot.

**Alternatives**: Final in-build `RUN grep -rF` — rejected, misses lower layers. No check — rejected,
violates FR-008 for the most common real configuration mistake. Docs-only guidance — kept as a
complement (runbook: reference the variable, e.g. `${AUTONOMOUS_REGISTRY_TOKEN_X}` in a committed
`.npmrc`), not a substitute.

## R6. Keeping tokens out of build output and the build log (FR-008)

**Decision**: `run_build` masks each output line before writing it to `build.log` and before the
`BuildTracker` sees it: every token value is replaced by `[masked:AUTONOMOUS_REGISTRY_TOKEN_<NAME>]`,
longest first (same format as `CredentialMask`). The failure tail reads the masked log only. Same mask
for `report_failure`'s permission parsing.

**Rationale**: The 40-line failure tail is the log's tail, so masking at write time covers the log and
the shown output with one edit, independent of the command's behaviour (Assumption: "does not depend on
the manager's command being well behaved"). Tokens are single-line and ≥ 8 chars, so line-level exact
replacement is sound.

**Alternatives**: Mask only the tail — rejected, the kept log would hold the token.

## R7. Delivering tokens to sessions, not to the sidecar (FR-010, FR-011)

**Decision**: After `target_image_ensure`, a wrapper step `registries_apply` calls `target_file.py
registries --repo <target> --write-overlay $state_root/registries/$segment/applied.compose.json`. The
overlay lists each variable with a `null` value (name-only passthrough, Compose reads the value from
the wrapper's env) under `dev`, `console` and `release` only, and is appended to `compose_files`. No
overlay without registries. `config/runtime.exs` does **not** capture/delete these variables, so the
VM's OS env keeps them and every session inherits them (no per-phase filter, FR-011).

**Rationale**: Compose passes only listed variables, so the engine sidecar (`compose.engine.yaml`, not
in the overlay) never receives them (SC-005). Names-only keeps every token off disk. The 058 volumes
overlay already proves generated JSON overlays at that path shape. Inheritance is the existing session
env contract (`session_env_inheritance_test`), so no `PhaseRequest` change is needed.

**Alternatives**: `env_file` — rejected, writes tokens to disk. Inject in `PhaseRequest` launch env —
rejected, needs a capture/delete plus a new launch-env field at five session sites for the same result.
Static compose file — impossible, names are dynamic.

## R8. Masking coverage (FR-012, SC-004)

**Decision**:
- `CredentialMask.pairs/0` adds `RegistryTokens.pairs(System.get_env())`: every OS env variable whose
  name starts with `AUTONOMOUS_REGISTRY_TOKEN_` and whose value is ≥ 8 chars. Inside the container
  only declared registries' variables exist (overlay passthrough; the `AUTONOMOUS_` prefix is reserved
  for manager/volume `env`, so the image cannot set one), so this equals the declared set without
  depending on the declared-environment JSON decoding.
- `CredentialMask.mask/2` gains a tuple clause (failure reasons are tuples).
- `Store.Writer.record_phase_attempt/2` and `record_remediation_attempt/2` mask the `:transcript` body
  and the attempt maps (reason/excerpt) before the Mnesia write.
- Conversation file and `/live` are already masked by `ConversationRecorder`; Run Detail, Transcripts
  and the console read only masked sources.

**Rationale**: Today the mask covers the conversation recorder, issue reads and the declared-env view,
but the stored transcript and failure excerpts are written raw. SC-004 counts transcripts and store
records, so the write edge in `Writer` is the one place that closes both. Masking existing credentials
there too is a strict improvement with no behaviour change for an unaffected value.

**Alternatives**: Read registry names from `DeclaredEnvironment` — rejected, a malformed or absent
declared JSON would silently disable masking. Mask in the console renderer — rejected, the store would
still hold clear text.

## R9. What the orchestrator learns about registries (FR-013, FR-017)

**Decision**: `target_image.py ensure --declared-out` adds `registries: [{name, ecosystem, url}]` to
the declared environment JSON v1 **only when** at least one registry is declared (no key otherwise:
byte-identical declared JSON, SC-007). Never `scope`, never a variable name or value.
`DeclaredEnvironment` decodes it (absent ⇒ `[]`, malformed ⇒ `{:error, "missing or malformed
registries"}`); `Web.DeclaredEnvironmentView` and `ConfigLive` show a `registries` row. `declared.json`
is rewritten on reuse too, so a registry-only edit shows after restart.

**Rationale**: The 054/055 path already carries "what the container was built from" to Configuration;
one optional key reuses decoder, view and capture. FR-013 limits the page to name, ecosystem and URL.

**Alternatives**: A separate `AUTONOMOUS_REGISTRIES` variable — rejected, a second capture/delete and
decoder for three fields the existing JSON can carry.

## R10. Constitution

**Decision**: Amend Principle III to **13.0.0** (MAJOR: relaxes limit (5)'s "no credential" MUST and
adds a session credential class) in this slice:
- limit (5): manager/setup build steps MAY read a declared registry's token, delivered as a build
  secret for that step only and verified absent from every layer;
- new limit (8): the file may declare `[[registry]]` (name, ecosystem, url, optional scope) and never a
  credential; tokens come only from host `AUTONOMOUS_REGISTRY_TOKEN_<NAME>`, reach agent services and
  every orchestrator session (the one credential class sessions receive), never the engine sidecar, and
  are masked wherever recorded.

**Rationale**: Without the amendment the plan violates limit (5) as written. The spec's Assumption
defers amendments "except where this feature needs" one; this is that case. Earlier slices (055, 058,
059) amended in-slice the same way.

**Alternatives**: Record a deviation in Complexity Tracking — rejected, the change is permanent
behaviour, not a deviation.
