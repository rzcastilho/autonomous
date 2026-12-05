# Implementation Plan: Capabilities in the target image

**Branch**: `055-capabilities-in-target-image` (stacked on `054-declared-environment-in-console`) | **Date**: 2026-11-23 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/055-capabilities-in-target-image/spec.md`

## Summary

A target declares `web`, `desktop`, `android` and `docker` under `[image.capabilities]` in
`.autonomous.toml`, and only that target pays for them. Each capability is an
orchestrator-owned recipe: a `sh` script in `scripts/capabilities/`, plus one row in a
stdlib registry, `scripts/capabilities.py`, that holds the parameters, the variables, the
order and the label. `target_file.py` validates the table and, with
`--print-capabilities`, gives the wrapper one `web=… desktop=… android=… docker=…`
line. `target_image.py ensure` emits the recipes in use as the first target layers. It
hashes the digest of each recipe only while it is in use, and adds a `capabilities` change
category. With no capability on, the tag stays byte-identical to 053. In the wrapper, a new
step `capabilities_apply` runs right after the file check. It refuses `--viewer` without
`desktop` (exit 2). It turns `docker = true` into the existing `with_docker` path, so the
sidecar, refusals and cleanup are unchanged. It turns `android = true` into the existing
`/dev/kvm` block. A missing local engine image is built under the segment lock by
`target_image.py engine` (84 on failure). The declared environment gains a `capabilities`
key, and the Configuration group lists it. The base `Dockerfile` puts its web and Android
`ENV` lines in flag-selected stages, so a base built without flags carries no recipe
variable. The flags themselves are unchanged. Constitution 10.0.0 → 11.0.0 (Principle III:
the sidecar and `/dev/kvm` may follow the file).

## Technical Context

**Language/Version**: POSIX `sh` (wrapper, recipes), Python ≥ 3.11 stdlib (`target_file.py`, `target_image.py`, new `capabilities.py`, `volumes.py`), Elixir 1.20.2-otp-28 (decoder + view + `ConfigLive` markup)

**Primary Dependencies**: none new. Recipes reuse the pins already in `Dockerfile` (`DOCKER_VERSION` 29.9.2, `COMPOSE_VERSION` 5.6.1, `BUILDX_VERSION` 0.38.1, `NODE_MAJOR` 22, `ANDROID_*`) and the upstream installers the flags use today (npm `playwright`, Google cmdline tools, docker static tarballs)

**Storage**: Docker images and labels (+ `dev.autonomous.target.capabilities`); `~/.autonomous/target-images/<segment>/{build.lock,build.log,declared.json}`. Store schema stays v10

**Testing**: ExUnit via `mise exec -- mix test`. Python through `System.cmd("python3", ["-I", …])` (pattern of `target_file_py_test`). Wrapper through `Autonomous.StubDocker` (gains an `engine` image build and the capabilities line). Real builds by hand: `scripts/container-smoke.sh capabilities`

**Target Platform**: Linux host, Docker Engine + Compose v2 (≥ 2.24.4 when `docker` is on). Local and published bases

**Project Type**: CLI wrapper + host-side build driver inside an Elixir/OTP project, plus one read-only console group

**Performance Goals**: no extra docker call when no capability is on. A reuse start with capabilities reads ≤ 4 small script files for hashing. Recipe build time is dominated by downloads (browsers ~400 MB, Android SDK ~1.5 GB) and is paid once per tag

**Constraints**: SC-004 identity equality (no `G` bump, table stripped from the hash). `--viewer` refusal before any pull, build, container, network or volume. No session sees a new variable except recipe variables in the image (FR-027). Default suite hermetic. No store change, no TOML in Elixir (FR-025)

**Scale/Scope**: 4 recipes, 1 parameter. One image per segment at steady state. One shared `autonomous-engine:local`

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Note |
|---|---|---|
| I. Pure Core, Isolated Contracts | Pass | The Elixir change is pure: the decoder gains an optional key, and the view gains a row list. Docker, BuildKit and the recipe content stay host-side in Python and `sh`. |
| II. Fail Loud at Boundaries | Pass | Every schema error is named by key, in one block (exit 2). `--viewer` without `desktop` is refused before anything exists. A recipe build failure names `capability: <name>` (84). An engine image build failure names `engine image` (84). A missing `/dev/kvm` keeps today's warning, which is a decision in the spec, not a silent degrade. |
| III. Container-Bounded Execution | **Amendment, MAJOR (11.0.0)** | 10.0.0 says the sidecar is created "only [by] the operator's explicit `--docker` option". Now `docker = true` in the target file creates it, and `android = true` selects `/dev/kvm` passthrough for the agent container. Amendment: (a) the sidecar is created by `--docker` **or** `docker = true`. (b) New limit (6): the file switches on only orchestrator-owned recipes. Their only start effects are the rootless sidecar and `/dev/kvm` passthrough. The file can name no device, privilege, mount or recipe content. The agent container still gains no privilege for the sidecar. Loosening a MUST-level limit is MAJOR (precedent: 9.0.0, 10.0.0). |
| IV. Cost Transparency | Pass | Not touched. |
| V. Human-in-the-Loop | Pass | Not touched. |
| VI. Idiomatic Elixir/OTP | Pass | One embedded struct and one list in the view state. No process. |
| VII. Operator Surfaces | Pass | Existing classes only (`record-block-fields`, `config-instance-id`). No token or literal, and `design_contract_test` is unchanged. Terminal lines name the capability step, and the `changed:` line names `capabilities`. |
| Technology Stack | Pass | No new runtime dependency. |
| Quality & Test Discipline | Pass | Every new test is hermetic: a stub `docker`, temporary repos, and pure tables. A pin guard ties the recipes to the `Dockerfile` `ARG` defaults. |
| Development Workflow | Pass | Nothing is written into a target or a worktree. Docs are updated in the same change. |

**Post-design re-check**: unchanged. The design adds no store field and no process. With no
capability, the start argv sequence is byte-identical to 054. Only Principle III needs the
amendment above. It is tracked in Complexity Tracking and lands in the same change
(`.specify/memory/constitution.md` 11.0.0 with a Sync Impact Report).

## Project Structure

### Documentation (this feature)

```text
specs/055-capabilities-in-target-image/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── target-file-capabilities.md    # schema, violation reasons, --print-capabilities
│   ├── target-image-capabilities.md   # hash, layer order, labels, `engine` subcommand
│   ├── wrapper-cli.md                 # start step 5a capabilities_apply, engine_preconditions, volumes
│   └── declared-environment.md        # additive `capabilities` key, decoder, group markup
└── tasks.md                           # /speckit-tasks (not created here)
```

### Source Code (repository root)

```text
scripts/
├── capabilities.py              # NEW: registry (order, params, variables, labels, script paths), digest, variables_in_use
├── capabilities/
│   ├── web.sh                   # NEW: Node if missing, playwright@$PLAYWRIGHT_VERSION, 3 browsers --with-deps
│   ├── desktop.sh               # NEW: WITH_DESKTOP apt list
│   ├── android.sh               # NEW: WITH_ANDROID block (JDK, cmdline tools, sdkmanager, AVD)
│   └── docker.sh                # NEW: WITH_DOCKER block (static client, compose, buildx)
├── target_file.py               # + image.capabilities schema, one-setter vs recipes, --print-capabilities
├── target_image.py              # + capability layers, hash input, category label, declared key, `engine` subcommand
├── volumes.py                   # + context `capability_vars` one-setter check
├── autonomous                   # + capabilities_apply (viewer 2, docker, android), viewer overlay moved, engine build branch
├── container-entrypoint.sh      # desktop refusal text names image.capabilities.desktop
└── container-smoke.sh           # + `capabilities` subcommand (quickstart table)
Dockerfile                       # web/android ENV into flag-selected stages (cap-web-0|1, cap-android-0|1); flags unchanged

lib/autonomous/
├── declared_environment.ex      # + Capabilities struct, optional `capabilities` decode
└── web/
    ├── declared_environment_view.ex   # + capabilities rows
    └── live/config_live.ex            # + `capabilities` dt/dd in the declared-environment group

test/support/stub_docker.ex      # + engine image build (`docker build --target engine`), /dev/kvm seam reused
test/autonomous/
├── capability_recipes_test.exs        # NEW: registry ↔ scripts, pin guard vs Dockerfile ARGs
├── container_capabilities_cli_test.exs # NEW: start step 5a, viewer refusal, docker/android from file, engine build, FR-026
├── target_file_py_test.exs            # + schema table, --print-capabilities, one-setter
├── target_image_py_test.exs           # + hash/SC-004/SC-005, order, labels, declared key, engine subcommand
├── volumes_py_test.exs                # + capability_vars
├── declared_environment_test.exs      # + capabilities decode (absent/present/malformed)
├── ci_bake_guard_test.exs             # + stage-selected ENV still flagged in the published targets
└── web/config_live_declared_env_test.exs # + capabilities rows / none line

.specify/memory/constitution.md   # 11.0.0, Principle III, Sync Impact Report
CLAUDE.md, docs/container.md, docs/runbook.md, docs/enforcement.md
```

**Structure Decision**: as in 052–054. Host-side stdlib Python beside `target_file.py` and
`target_image.py`, loaded by path. One new wrapper function at the point the spec names.
Recipe content in reviewable `sh` files. The console change is limited to the pure
decoder and view and one markup block.

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| Principle III (10.0.0): the sidecar is created "only [by] the operator's explicit `--docker` option" | US2/FR-014: `docker = true` must bring up the sidecar with no flag, because a published-image target cannot carry a build flag and the need belongs to the target. | Keep `--docker` mandatory and only check the file: operators must still remember the flag per target, which is the problem the slice removes. Amending III to 11.0.0, with limit (6) on what the file can switch on, keeps the boundary explicit. |
| `Dockerfile` base restructured (flag-selected stages) in a slice that "retires nothing" | US1 scenario 2 and FR-007a test absence of recipe variables on an unflagged base, and today's base sets them unconditionally. | Empty-valued variables (still present, and Playwright reads them). Treating absence as target-layer-only (contradicts the clarified scenario). The flags and their content are unchanged, so FR-024 holds. |
