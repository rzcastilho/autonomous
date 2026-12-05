# Implementation Plan: Target image build

**Branch**: `053-target-image-build` (stacked on `052-target-file-start-refusal`) | **Date**: 2026-11-21 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/053-target-image-build/spec.md`

## Summary

Every `shell`, `console` and `release` start runs in an image built from the target's
own `.autonomous.toml`. After the file validates and the instance segment is known,
the wrapper computes `autonomous-target-<segment>:<hash16>`. The hash covers the base
image ID, the normalized `[image]` table and the bytes of each manager file. The
wrapper reuses the image when the tag exists and builds it otherwise: packages,
then managers, then setup, then closing permission and agent-CLI checks, all as
root, with no host mount and no credential. The start prints one tag line and
one line per build step. A failed build exits **84**, names the step, and shows a
40-line tail and the log path. After a build, old images of the segment that no
container uses are removed, and `stop --purge` removes all of them.

Approach: one new stdlib script, `scripts/target_image.py ensure`. It hashes, locks,
generates the context, runs `docker build`, prints the step lines and cleans up.
`scripts/autonomous` calls it from one function, `target_image_ensure`, and points the
agent services at the tag through a new overlay, `compose.target-image.yaml`. During
planning we found that the Erlang VM prepends its own `erts-*/bin:bin` to the `PATH`
that sessions inherit. Each session's launch env therefore prepends
`AUTONOMOUS_VOLUME_PATH:AUTONOMOUS_TARGET_PATH` through a new pure module,
`Autonomous.SessionPath` (spec FR-011/FR-027 amended, operator decision 2026-11-21).
The entrypoint gains a first step, `target_path_strip`, that removes the target dirs
from `PATH` so its helpers and the VM run on the base toolchain. The store does not
change. Constitution 9.0.0 → 10.0.0 (Principle III).

## Technical Context

**Language/Version**: POSIX `sh` (wrapper), Python ≥ 3.11 stdlib (`tomllib`, `hashlib`, `fcntl`, `subprocess`), Elixir 1.20.2-otp-28 (one pure module + `PhaseRequest`)

**Primary Dependencies**: none new. Host Docker Engine with BuildKit (default since Engine 23), `python3` (required since 052). In the image: `setpriv` (util-linux, verified present)

**Storage**: Docker images and labels. `$HOME/.autonomous/target-images/<segment>/{build.lock,build.log}`. Store schema stays v10

**Testing**: ExUnit through `mise exec -- mix test`. Python via `System.cmd("python3", ["-I", …])` (pattern of `target_file_py_test.exs`). Wrapper via `Autonomous.StubDocker`, extended with a build and target-image script. Real engine by hand: `scripts/container-smoke.sh target-image`

**Target Platform**: Linux host, Docker Engine + Compose v2. Published images under any non-root UID (feature 050)

**Project Type**: CLI wrapper + host-side build driver inside an Elixir/OTP project

**Performance Goals**: a reuse start adds at most two `docker image inspect` calls plus one lock (well under 1 s, SC-010). The cost of a build is dominated by the declared commands

**Constraints**: no container, network, volume or store record from a failed build (FR-022). No credential or host path in the build (FR-009). Default suite stays hermetic. Launch env byte-identical when nothing is declared (FR-027)

**Scale/Scope**: one image per segment at steady state. Typically 1–5 managers and 0–20 commands per file

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | Note |
|---|---|---|
| I. Pure Core, Isolated Contracts | Pass | `SessionPath` is pure (env map in, string or `nil` out). `PhaseRequest` reads `System.get_env/1` at the edge, as it does for the other session settings. The Docker and BuildKit contracts stay host-side in `target_image.py`. |
| II. Fail Loud at Boundaries | Pass | A failed build refuses the start with its own code (84), the step, the tail and the log path. The permission and agent-CLI checks fail at build, not in a session. An unmappable step degrades to `build` and is never hidden. |
| III. Container-Bounded Execution | **Amendment, MAJOR (10.0.0)** | 9.0.0 says that the orchestrator reads exactly one target file and that "nothing else under the target configures it". This slice copies the manager `files` that `.autonomous.toml` names into the build and hashes them, and runs target-declared commands at build. Amendment: (a) manager files named by the file are build inputs, copied verbatim and never interpreted by the orchestrator; (b) a new bullet: target-declared commands run only inside an image build, as root, with no host path, no credential and no privilege beyond the build. The limit "nothing else under the target configures it" is loosened, and target-declared commands become executable at build. Governance (constitution § Governance) classes a backward-incompatible principle change as MAJOR, as for 8.0.0 and 9.0.0. |
| IV. Cost Transparency | Pass | Not touched. |
| V. Human-in-the-Loop | Pass | Not touched. |
| VI. Idiomatic Elixir/OTP | Pass | One small pure module and a `Map.put` guarded by `nil`. There is no new process. |
| VII. Operator Surfaces | Pass | No console change (the declared environment in the console is slice 003). Terminal lines say what happened: reused or built, and what changed. |
| Technology Stack | Pass | No new runtime dependency. Python stdlib is already a wrapper requirement. |
| Quality & Test Discipline | Pass | New tests are hermetic: a stub `docker`, temp repositories, pure-function tables. Real builds run only in the smoke target. |
| Development Workflow | Pass | No file written into a target or a worktree. The tag is printed only (FR-019). |

**Post-design re-check**: unchanged. The design adds no store field and no process. It
writes nothing to the target. It creates no container before the build except the existing
`--rm` identity container. Cleanup is scoped by label to one segment. The application change is
limited to the launch env `PATH`, which is absent when nothing is declared.

## Project Structure

### Documentation (this feature)

```text
specs/053-target-image-build/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── wrapper-cli.md      # start order, target_image_ensure, stop --purge, exit 84, overlay
│   ├── target-image.md     # target_image.py ensure: Dockerfile shape, lines, failure block
│   └── session-path.md     # SessionPath.prefixed/1 + PhaseRequest launch env
└── tasks.md                # /speckit-tasks (not created here)
```

### Source Code (repository root)

```text
scripts/
├── autonomous                 # + target_image_ensure; 75 check moved up and repeated; stop --purge images; exit 84 in header
├── target_image.py            # NEW: `ensure`; stdlib; hash, lock, generate, build, lines, cleanup
├── target_file.py             # unchanged (validation stays the gate)
├── container-entrypoint.sh    # + first step `target_path_strip` (smoke hook `target-path`)
└── container-smoke.sh         # + `target-image` subcommand (quickstart table)
compose.target-image.yaml      # NEW: image/AUTONOMOUS_IMAGE for dev, console, release

lib/autonomous/
├── session_path.ex            # NEW: pure prefixed/1
└── phase_request.ex           # session_metadata/1 adds "PATH" when prefixed/1 is non-nil

test/support/
├── stub_docker.ex             # + :base_id, :target_images, :build {exit, output}, image ls/rm, ps ancestor
└── target_file_case.ex        # reused (temp repo + file)

test/autonomous/
├── target_image_py_test.exs           # NEW: hash/normalization, Dockerfile + context, step table, lines, failure block, cleanup selection, lock wait
├── container_target_image_cli_test.exs # NEW: start order, reuse/build/84, zero side effects on failure, overlay, FR-026, stop --purge
├── session_path_test.exs              # NEW: contract table
├── session_env_inheritance_test.exs   # + target prefix case; doc updated
└── container_*_cli_test.exs           # adjusted where they assert exact docker call sequences

.specify/memory/constitution.md   # 10.0.0, Principle III, Sync Impact Report
CLAUDE.md, docs/container.md, docs/runbook.md, docs/enforcement.md
```

**Structure Decision**: host-side shell + Python, following features 041 and 052 (script
beside `volumes.py`/`target_file.py`, one wrapper function per step), plus one
pure Elixir module at the session boundary, plus one entrypoint step
(`scripts/container-entrypoint.sh`: `target_path_strip`, first step).

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| Principle III (9.0.0): "nothing else under the target configures it", while manager files are now read and copied into a build | The tools a manager installs are stated in the manager's own files (macro spec FR-2.6). Copying them is the only way to install the right versions without the orchestrator knowing any manager. | List tools and versions in `.autonomous.toml`: duplicates the manager's own file and means the orchestrator has to know every manager. Read manager files from the image at run time: back to installing at run time, which is the problem this slice removes. Amending III to 10.0.0 makes the rule say what is true. |
| Application change in a wrapper slice (FR-027 amended) | The VM's `erlexec` prepends `erts-*/bin:bin` to the inherited `PATH`, and in the dev shape `mise exec` puts the orchestrator's Erlang first. An image-only `PATH` cannot put the manager `path` first (verified). | Chosen complement: the entrypoint *strips* the target dirs (never prepends), so its helpers and the VM run on the base toolchain while sessions get the prefix back from the launch env. Rejected: prepend in the entrypoint: in the dev shape the VM could boot on a target's `erl`, and in the release shape erlexec re-prepends anyway. Accept the shadowing: Erlang/Elixir targets would run the orchestrator's `erl` in sessions, which breaks SC-001. |
