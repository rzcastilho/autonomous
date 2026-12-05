# Implementation Plan: Private registries

**Branch**: `060-private-registries` (stacked on `059-run-defaults-in-target-file`) | **Date**: 2026-11-25 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/060-private-registries/spec.md`

## Summary

Add `[[registry]]` (`name`, `ecosystem`, `url`, optional `scope`; no credential key, no userinfo in
`url`) to `.autonomous.toml`, validated by `scripts/target_file.py` in the one violation block. A new
`target_file.py registries` subcommand, called at the end of the wrapper's `target_file_check`, refuses
the start with exit **85** naming every declared registry whose host variable
`AUTONOMOUS_REGISTRY_TOKEN_<NAME>` is unset, empty or shorter than 8 characters — before any pull,
identity container, image, container, network or volume. During the target image build, manager
`install`/`run` and `setup` steps get one BuildKit secret mount per registry plus a prelude that exports
the variable for that step only (`docker build --secret id=<name>,env=<VAR>`); output lines are masked
before they reach `build.log` or the failure tail, and a post-build `docker save` scan removes the image
and fails (84) if any layer holds a token. The registry table never enters the image hash. Tokens reach
sessions through a names-only Compose overlay on `dev`/`console`/`release` (never `engine`); the VM keeps
them in its OS env so every session inherits them. `CredentialMask` adds every
`AUTONOMOUS_REGISTRY_TOKEN_*` value, gains tuple support, and is applied at the store write edge
(one helper behind every `Mnesia.write` in `Store.Writer`: attempts, transcripts, escalations,
terminal reasons, clarify rounds). The declared-environment JSON gains an optional `registries` key
(name, ecosystem, url) shown on Configuration. Constitution 13.0.0 amends Principle III. No registry ⇒
every argv, Dockerfile, declared JSON and session env byte-identical to 059.

## Technical Context

**Language/Version**: Elixir 1.20.2-otp-28 (via `mise exec`); Python ≥ 3.11 stdlib (`tomllib`,
`tarfile`) for `scripts/target_file.py` and `scripts/target_image.py`; POSIX sh (`scripts/autonomous`).

**Primary Dependencies**: Docker with BuildKit (`docker build --secret`, `RUN --mount=type=secret`;
default builder since Docker 23), Docker Compose (overlay passthrough), Phoenix LiveView (console). No
new dependency.

**Storage**: No store schema change (stays v11). Host file `declared.json` gains an optional key; new
names-only overlay `~/.autonomous/registries/<segment>/applied.compose.json`.

**Testing**: ExUnit. New: `registry_tokens_test`. Extended: `target_file_py_test` (grammar, `registries`
subcommand, exit 85, overlay), `target_image_py_test` (mounts, prelude, argv, masked log, layer scan,
tag unchanged, byte-identical without registries; the `--secret` guard narrowed to the one allowed
form), `container_target_file_cli_test` (85 before any docker call; no-registry argv identical),
`container_target_image_cli_test` (overlay in compose files, no `engine` entry), `credential_mask_test`
(registry pairs, tuples), `declared_environment_test`, `web/declared_environment_view_test`,
`web/config_live_declared_env_test`, `session_env_inheritance_test`, a Writer masking test. Smoke:
`scripts/container-smoke.sh registries` (by hand).

**Target Platform**: Linux container via `scripts/autonomous`; host for `mix test`.

**Project Type**: OTP application + CLI wrapper + host-side validator/image builder.

**Performance Goals**: N/A for starts without registries. With registries: one extra `python3` call at
step 5 and 8a; one `docker save` stream scan after a real build (not on reuse).

**Constraints**: Token never on argv, in a file, layer, log, printed line or record in clear (FR-008,
FR-012, SC-003/004); refusal before anything exists (SC-002); tag independent of `[[registry]]`
(SC-006); no registry ⇒ byte-identical start (SC-007); sidecar env token-free (SC-005); orchestrator
never reads TOML and never configures a package manager (FR-014).

**Scale/Scope**: 1 new pure module (`RegistryTokens`); edits to `CredentialMask`, `Store.Writer`,
`DeclaredEnvironment`, `Web.DeclaredEnvironmentView`, `ConfigLive`; `target_file.py`,
`target_image.py`, `scripts/autonomous`, `scripts/container-smoke.sh`; constitution; docs (runbook,
container, enforcement, CLAUDE.md).

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Note |
|-----------|--------|------|
| I. Pure core, isolated contracts | Pass | `RegistryTokens` is pure (env map in, pairs out); the single env read stays in `CredentialMask.pairs/0`. No decision surface touched. |
| II. Fail loud at boundaries | Pass | Every grammar error in the one block (2); missing/short token refused at start (85) naming every variable; a leaked token fails the build (84) and removes the image instead of reusing it; strict decoder for `registries`. |
| III. Container-bounded execution | **Amend → Pass** | Limit (5) says build commands run "with no credential" and sessions currently receive no credential class. This feature needs both. Constitution **13.0.0** (MAJOR): limit (5) allows a declared registry's token as a per-step build secret, verified absent from every layer; new limit (8) defines `[[registry]]` (no credential in the file; tokens only from host `AUTONOMOUS_REGISTRY_TOKEN_<NAME>`; to agent services and every session; never the engine sidecar; masked wherever recorded). Still one file, operator checkout only, nothing written into the target, no device/privilege/mount named. Research R10. |
| IV. Cost transparency; drain, don't kill | N/A | No cost or drain path. |
| V. Human-in-the-loop escalation | N/A | No gate change. |
| VI. Idiomatic Elixir/OTP | Pass | Tagged-tuple decode; no process added. |
| VII. Operator surfaces tell the truth | Pass | Configuration shows exactly what was declared (name, ecosystem, URL), `no registries declared` otherwise; existing classes only; masks shown as `[masked:VAR]`, never blanked. |

**Post-design re-check**: Pass with the 13.0.0 amendment. Design adds no privilege, device, host mount
or store change; the only new argv element is `--secret id=<name>,env=<VAR>`; the engine sidecar gets
nothing new.

## Project Structure

### Documentation (this feature)

```text
specs/060-private-registries/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── target-file-registry.md
│   ├── wrapper-cli.md
│   ├── target-image-registry.md
│   ├── declared-environment.md
│   └── session-env-and-mask.md
├── checklists/
└── tasks.md             # /speckit-tasks
```

### Source Code (repository root)

```text
scripts/
├── target_file.py        # TOP_KEYS + "registry"; validate_registries(); registry_variable();
│                         #   `registries` subcommand (exit 85, --write-overlay)
├── target_image.py       # Plan.registries (outside inputs); secret mounts + prelude on manager/setup
│                         #   RUNs; --secret argv; line masking; post-build layer scan; declared
│                         #   `registries`
├── autonomous            # target_file_check: `registries` call; registries_apply step (overlay)
└── container-smoke.sh    # `registries` step
lib/autonomous/
├── registry_tokens.ex    # NEW pure: prefix/0, variable/1, pairs/1
├── credential_mask.ex    # pairs/0 + registry pairs; mask/2 tuple clause
├── store/writer.ex       # one masking helper behind every Mnesia.write
├── declared_environment.ex          # Registry struct, `registries` decode
└── web/
    ├── declared_environment_view.ex # registries rows
    └── live/config_live.ex          # registries entry in the declared-environment group
.specify/memory/constitution.md      # 13.0.0, Principle III limits (5) and (8)
docs/runbook.md, docs/container.md, docs/enforcement.md, CLAUDE.md
test/autonomous/
├── registry_tokens_test.exs         # NEW (incl. Python/Elixir derivation parity)
└── target_file_py_test, target_image_py_test, container_target_file_cli_test,
    container_target_image_cli_test, credential_mask_test, declared_environment_test,
    web/declared_environment_view_test, web/config_live_declared_env_test,
    session_env_inheritance_test, store writer masking (extended)
```

**Structure Decision**: Existing layout. One new pure module; everything else extends the module that
already owns the concern (validator, image builder, wrapper, mask, store writer, declared environment).
`config/runtime.exs` and `PhaseRequest` are deliberately untouched: inheritance is the delivery path.

## Complexity Tracking

No unjustified violation (Principle III is amended, not deviated from). Choices worth naming:

| Choice | Why Needed | Simpler Alternative Rejected Because |
|--------|------------|-------------------------------------|
| Post-build `docker save` layer scan | FR-008/SC-003 are MUSTs and a manager command can persist the token (e.g. `.npmrc`); a leaking image must not be reused | Trusting the secret mount alone leaves the most common mistake undetected; an in-build `grep` misses files deleted in later layers |
| New exit code 85 | Missing host secret is a different fix from an invalid file (different closing line) | Reusing 2 would print "fix .autonomous.toml" for a host-env problem |
| Masking at `Store.Writer` | SC-004 counts transcripts and store records, which are written raw today | Masking in the console leaves clear text in the store |
