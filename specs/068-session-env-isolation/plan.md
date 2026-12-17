# Implementation Plan: Session environment isolation

**Branch**: `068-session-env-isolation` | **Date**: 2026-12-16 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/068-session-env-isolation/spec.md` (GitHub issue #89)

## Summary

Sessions inherit the orchestrator VM's environment, so variables that exist only to run the
orchestrator reach every agent process. These are `MIX_ENV`, `MIX_ARCHIVES`, `RELEASE_*`,
the `erl` start variables and `PHX_SERVER`. In issue #89 a leaked `MIX_ENV=dev` overrode a
target's `preferred_envs`.

The fix has five parts:

- A pure module, `Autonomous.SessionEnv`, holds the one orchestrator-only list (FR-002).
- `SessionEnv` builds an overlay that maps each list name to `false` (unset), or to the
  target's declared value. `PhaseRequest.session_env/1` merges this overlay. That function is
  the single site every session kind goes through (research R5).
- The `jido_harness` process drivers already unset a variable given as `false` under
  `env_mode: :overlay` (R1). No wrapper is needed, and the VM environment stays untouched
  (FR-006).
- `MIX_ENV` is no longer reserved in the target file, so a target can declare it (R4).
- A guard test compares each session kind's received environment with an empty-overlay
  baseline (R6). Docs and the constitution get a MINOR amendment.

## Technical Context

**Language/Version**: Elixir 1.20.2-otp-28 / Erlang/OTP 28.5.0.6 (mise). Python ≥ 3.11 stdlib
for `scripts/volumes.py`.

**Primary Dependencies**: `jido_harness` v3 (GitHub SHA `f810a4ca`, ACP transport, erlexec
driver). No new dependency and no version change.

**Storage**: N/A. No store change, schema stays v12.

**Testing**: ExUnit (`mise exec -- mix test`) with `Autonomous.FakeAcp` (it observes the agent
process's received environment through `FakeAcp.last_env/0`). Python validator rules are
tested through the existing `volumes_py_test` / `target_file_py_test`. Live verification is
manual (`/proc/<pid>/environ`, quickstart §3–5).

**Target Platform**: Linux container (dev and release images), host for development.

**Project Type**: OTP application (orchestrator) plus container wrapper scripts.

**Performance Goals**: N/A. Building the overlay costs one `System.get_env/0` and a map of
about 22 entries per session request.

**Constraints**: The orchestrator VM environment, distribution, `rpc`/`remote` and helper
commands must not change (FR-006, FR-007). A removed variable must be absent, never empty
(FR-005). Every non-listed inherited variable stays byte-identical (FR-004).

**Scale/Scope**: 1 new pure module. 1 builder change (`PhaseRequest`). 1 type change
(`SessionRequest.env`). 1 validator constant (`volumes.py`). 2 new test files plus edits to
3 existing ones. Docs (`container.md`, `enforcement.md`, `runbook.md`, `CLAUDE.md`).
Constitution 18.3.0.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Assessment |
|---|---|
| I. Pure Core, Isolated Contracts | PASS. `SessionEnv.overlay/2` is pure (it takes the VM names and the declarations). Reading the environment and the declarations stays at the existing edge (`PhaseRequest.session_env/1` already reads `System.get_env`). `Jido.Harness` is still named only in `Harness`, and `v3_request/1` doesn't change. |
| II. Fail Loud at Boundaries | PASS. No new failure path. An unparseable declaration already shows as `unavailable` (054), and isolation still applies, with the list removed and nothing set. |
| III. Container-Bounded Execution | PASS, and the feature strengthens it. "A session's environment is exactly what `.autonomous.toml` declares and the image built from it" now excludes the orchestrator's runtime variables. Limit (7) "non-reserved variables" still holds, because `MIX_ENV` leaves the reserved list only because the session now honours a declared value. The `RELEASE_` prefix and `PHX_SERVER` stay reserved. A **MINOR amendment (18.3.0)** names the exclusion in the fixed-environment bullet. |
| IV. Cost Transparency; Drain, Don't Kill | N/A. |
| V. Human-in-the-Loop Escalation | PASS. This removes a source of bogus `missing_dependencies` escalations (issue #89). Escalation behaviour is unchanged. |
| VI. Idiomatic Elixir/OTP | PASS. A plain module with module attributes and pure functions. No process. |
| VII. Operator Surfaces Tell the Truth | PASS. No console change. The docs (FR-009) state the exclusion, list the names and explain how to declare one. |
| Quality & Test Discipline | PASS. A guard in the default suite (FR-008). Existing inheritance expectations don't change (SC-004). |

No violations, so Complexity Tracking stays empty.

**Post-design re-check (after Phase 1)**: PASS. The design adds no process, no store field,
no console surface and no new dependency. The overlay keys are kept disjoint from the shell
limits, `PATH`, capability, registry and credential variables by test (data-model.md
invariants), so every earlier contract (032, 041, 048, 053, 054, 055, 059, 060, 066) is
unaffected.

## Project Structure

### Documentation (this feature)

```text
specs/068-session-env-isolation/
├── spec.md
├── plan.md                         # this file
├── research.md                     # R1–R8
├── data-model.md                   # list, declared variable, overlay, rule change
├── quickstart.md                   # suite, regression proof, live checks
├── contracts/
│   └── session-launch-env.md       # C1–C6
├── checklists/requirements.md
└── tasks.md                        # /speckit-tasks (not created here)
```

### Source Code (repository root)

```text
lib/autonomous/
├── session_env.ex                  # NEW: list (names/0, prefixes/0, orchestrator_only?/1),
│                                   #      overlay/2 (pure), declared/0 (edge reader)
├── phase_request.ex                # session_env/1 merges SessionEnv.overlay; `:declared_env` option
└── session_request.ex              # env type: String.t() | false

scripts/
└── volumes.py                      # RESERVED_VARIABLES drops MIX_ENV

test/autonomous/
├── session_env_test.exs            # NEW: pure overlay and invariants
├── session_env_isolation_test.exs  # NEW: FR-008 guard, every session kind, baseline (R6)
├── session_env_inheritance_test.exs# moduledoc notes 068; expectations unchanged
├── volumes_py_test.exs             # MIX_ENV accepted; RELEASE_*/PHX_SERVER still refused
└── target_file_py_test.exs         # manager env MIX_ENV accepted

docs/container.md, docs/enforcement.md, docs/runbook.md, CLAUDE.md   # FR-009
.specify/memory/constitution.md     # 18.3.0, Principle III fixed-environment bullet
```

**Structure Decision**: single OTP project. The change sits at the one request-build site
(`PhaseRequest`) plus one pure module, and the transport (`Harness`) doesn't change.

## Design notes for tasks

1. `SessionEnv.declared/0`: `DeclaredEnvironment.current/0` manager `env` ++
   `AppliedVolumes.current/0` volume `env`. Either error gives `[]` for that source. The
   `PhaseRequest` option `:declared_env` overrides it (tests).
2. `PhaseRequest.session_env/1`: compute `SessionEnv.overlay(Map.keys(System.get_env()),
   declared)` and merge it after `put_path/1`. Keep the moduledoc's "travel in
   `SessionRequest.env`" sentence, and add the 068 exclusion to it.
3. Existing assertions to re-check: `phase_request_test.exs:446` (`off.env == base.env`
   still holds, because both sides carry the same overlay) and `harness_request_test.exs:43`
   (pass-through). `session_env_inheritance_test` "no request builder sets or overrides the
   declared variable or PATH" still holds. Any test that asserts the env map's exact key set
   must add the overlay keys.
4. Guard (`session_env_isolation_test`): `async: false`. The baseline comes from a raw
   `SessionRequest.new!(env: %{}, …)` through `PhaseSession.run/3`. The kinds are
   `build(:plan)`, `build(:implement)` with chunk options, `build_remediation` (remediation
   and auto-remediation), `build(:describe)` and `build_init`. Each test pins `:repo` /
   `cwd` to `tmp_dir` (FakeAcp note in CLAUDE.md).
5. Constitution: bump 18.2.0 to 18.3.0 (MINOR, new normative sentence). Update the Sync
   Impact Report.
6. Follow-up, out of scope (research R2): `AUTONOMOUS_*` orchestrator variables
   (`AUTONOMOUS_SECRET_KEY_BASE`, `AUTONOMOUS_COOKIE_PATH`, …) and the toolchain defaults.

## Complexity Tracking

No constitution violations.
