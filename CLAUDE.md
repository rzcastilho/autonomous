# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

`autonomous` — an autonomous, spec-driven build pipeline on the BEAM.
It drives the GitHub Spec Kit loop (`/speckit.specify → clarify → plan → tasks →
analyze → implement → converge`) feature-by-feature through the Claude Code CLI.
Control plane = Jido/OTP; data plane = the `claude` CLI wrapped by the
`jido_harness` `:claude` provider. Per-phase model routing, an Opus reviewer
standing in for the human at `clarify`, a deterministic `analyze` gate, a
stacked sequential run over one feature at a time, and informational cost
accounting (no budget — feature 039).

Scope and history live in the numbered features under `specs/NNN-*/` (latest
071); each section below summarizes one. The pipeline was validated end to end
on the LedgerLite greenfield backlog (sibling target `../ledgerlite`, Python 3
stdlib): features built with tests, the seeded clarify trap escalated with
`## NEEDS HUMAN`, and `analyze` halted on a constitution Critical. Runs are
strictly one feature at a time (feature 019). Current store schema: **v14**
(`Store.Migrations`). Ops guide: `docs/runbook.md`; workflow diagram:
`docs/workflow.md`; container: `docs/container.md`.

**Session deadlines (mod-player 003 post-mortem).** The wall clock for a
harness session lives in `PhaseSession.reduce/2`, *inside* the action: it is
the only place a runaway `claude` subprocess can be shut down cleanly (the
SDK transport is linked, not exit-trapping — an outside kill orphans the CLI).
Phases get `Config.phase_timeout/0`; implement chunks scale up per task
(`Chunking.deadline_ms/2`). Every `AgentServer.call` that drives a session
waits `PhaseSession.call_timeout/1` (deadline + grace) so the deadline always
fires first. `config :jido_action` `default_timeout`/`default_max_retries` are
**both 0 on purpose** — the library timeout orphaned the CLI and its retry
silently re-ran a whole phase, then `AgentServer.call` returned `{:ok, agent}`
with stale state; `PhaseStep.ensure_recorded/3` now fails a phase whose call
came back without a new `history` entry. Each implement chunk session is its
own `:implement_chunk` phase-attempt row (no cost entry — the `:implement`
roll-up carries the step's actual summed cost).
Shell timeouts (feature 032) derive from the same deadline
(`ShellTimeouts.for_deadline/1`: max = min(45, d − 5) min), delivered through
the launch env and `--settings`, so the session deadline always fires first;
a command the CLI still moves to the background is caught by
`PhaseResult.stranded_background/1` and fails as `{:backgrounded_command, …}`.
Session death (feature 034): the stream fold runs in a `Task.Supervisor.async_nolink`
task under `Autonomous.SessionSup`, so a linked SDK server dying at startup (a
torn `~/.claude.json`) can no longer take the caller down or hang to the deadline.
`PhaseSession.reduce/2` returns `{:session_died, :start_failed | :ended_early,
excerpt}` within seconds (`SessionExit.classify/2` pulls the CLI's `stderr`);
`Pipeline` fails it as `{:session_died, phase, d}` (after branch-drift, ahead of
backgrounded/incomplete-session), `PhaseStep`/`Chunking`/`SessionRetry.once/2`
retry it once (never under supersession drain), and `Report.format_reason/1` renders it.

## Container workspace trust (feature 036)

The container entrypoint's `trust_workspaces` step (`trust-config` smoke hook) merges
`hasTrustDialogAccepted` records for exactly two paths — the target repo and the
worktree root (`AUTONOMOUS_WORKTREE_ROOT`, the sixth `Instance.env_lines/1` line, from
`Layout.worktree_root/2`) — into the container-private `~/.claude.json`: atomic,
idempotent, all other keys preserved, host config never written. Stderr lines parsed by
`WorkspaceTrust` (the only module that knows the CLI wording) are collected per session;
an untrusted-workspace observation only warns (`WorkspaceTrust.settle/2`) — since 039
there is no gate. `Report.format_reason({:untrusted_workspace, …})` stays as a renderer
for pre-039 records. See `docs/container.md`,
`docs/runbook.md`.

## Containerized runtime (feature 031)

Operate the orchestrator through the container: `scripts/autonomous` (build,
shell, console, release, stop) — see `docs/container.md`. The host remains
valid for `mise exec -- mix compile|test` and development. Smoke checks:
`scripts/container-smoke.sh [us1..us6|secrets|trust|sysdeps]` (by hand, not in the suite).
`--with-login` (feature 034) mounts the host `~/.claude.json` read-only at
`/home/autonomous/.claude.host.json`; the entrypoint validates it and atomically
seeds a container-private `~/.claude.json`, so a host CLI mid-write never tears
what a session reads. Host login changes need a container restart.

**`remote` vs `rpc`.** `scripts/autonomous remote` refuses (exit 2) when stdin is not a
terminal: on end of input `IEx.Server` calls `System.halt/1`, which under `--remsh` runs on
the release node and stops it (exit 0) with any run in flight. Script against a release
with `scripts/autonomous rpc --target <repo> '<expr>'` (`bin/autonomous rpc`, no shell
attached). Tests: `container_remote_cli_test` (`StubDocker` `:release_running`).

## Container system packages (feature 037)

`build --apt` is retired (feature 064, below): per-target OS packages are `image.apt` in
`.autonomous.toml`, built into the target image, and the base writes no `/etc/autonomous/apt-packages`.
Agent root is retired (feature 063, below): `--agent-root` is refused on every command. Every image (published ones included) also installs the committed default
list `scripts/apt/base-packages` (`build-essential`, `make`) in `base`, recorded at
`/etc/autonomous/base-apt-packages`, checked by `base_apt_packages_guard_test` and the CI
runtime check's `entrypoint` step. Smoke:
`scripts/container-smoke.sh sysdeps`. See `docs/container.md`, `docs/enforcement.md`,
`docs/runbook.md`.

## Fixed environment, agent root retired (feature 063)

A session's environment is fixed: exactly what `.autonomous.toml` (`image.apt|setup|manager`) declares
and the image built from it. Agent root (feature 037) is removed: no `sudo` in any image, no `AgentRoot`,
`AgentRootView`, `agent_root` entrypoint step/smoke hook, `AUTONOMOUS_AGENT_ROOT`, Configuration row or
`:agent_root` `PhaseRequest` option. `scripts/autonomous` refuses `--agent-root` on every command (exit 2,
before any docker call) pointing at `image.apt` and `image.setup`. `priv/prompts/fixed_environment.md`
(unconditional; `:implement`, `:converge`, both remediation builders) tells a session not to install by
hand, to stop and append `## NEEDS HUMAN` (one backtick-named bullet per dependency) to **this feature's**
`spec.md` when a dependency is missing, to check and delete that section on resume, and to change the
environment by editing `.autonomous.toml` in its branch. Orchestrator side: `NeedsHuman.dependency_names/1`
(pure) and `NeedsHuman.Scan.missing_dependencies/2` (edge); `RunFeaturePhase` (`:implement`, `:converge`),
`RunRemediation` and `RunAutoRemediation` classify after branch drift and session death, ahead of the
background-wait gate, into `%{missing_dependencies: names}`; `Pipeline.next/3`, `Chunking.next/2` row M,
`ChunkRunner`, `AnalyzeRunner` and the pre-phase remediation path end the feature
`{:escalated, {:needs_human, {:missing_dependencies, names}}}` (never retried by `PhaseStep`; a backlog
run parks). `Report.format_reason/1` renders `needs human — missing dependencies: …`. The orchestrator
never edits `spec.md`: the operator edits `.autonomous.toml`, restarts, and `continue_run/1`/`resume/2`
resume at the checkpointed phase; the session deletes the section once every name is present. PR bodies
gain an environment note when the change set touches `.autonomous.toml` or a declared manager file
(`EnvironmentChange.pr_note/2`, `Worktree.changed_paths/3`, `PrText` `:environment_note`): effective after
merge and container restart. Constitution 16.0.0 (Principles III, V). No store change.
See `docs/container.md`, `docs/enforcement.md`, `docs/runbook.md`,
`specs/063-fixed-environment-agent-root-removal/`.

## Container engine sidecar (feature 046)

Opt-in rootless container engine for targets whose build/tests start containers. Since
feature 064 only `docker = true` under `[image.capabilities]` in `.autonomous.toml` creates it
(`--docker` is refused on every command; the docker client lives in the target image; a start with
a missing `autonomous-engine:local` builds it through `target_image.py engine`); the start then adds
`compose.engine.yaml`: a `privileged` sidecar running a **rootless** engine on
`tcp://127.0.0.1:2375`, repo/state mounted at the same paths, labelled storage volume
(`dev.autonomous.kind=engine-storage`). Agent services use `network_mode: service:engine`
(hostname/port/extra-host reset) and gain no privilege; the host `docker.sock` is never
mounted (`container_engine_guard_test`). Wrapper refuses with exit 77 (sidecar could not
start) or 78 (not ready within `AUTONOMOUS_ENGINE_TIMEOUT`, default 60 s), removing what it
created; 5/3 for missing client/old Compose; `stop` detects the labelled sidecar, `--purge`
and `reset-cache --engine` clear storage. Entrypoint step `container_engine` probes, sweeps,
then exports `AUTONOMOUS_CONTAINER_ENGINE=1`. `Autonomous.ContainerEngine` (advertisement
from env, prompt note via `PhaseRequest` `:container_engine`, `cleanup/1`) removes all
containers/networks/volumes — never images — in `FeatureRunner` `try … after` around every
phase step (implement once, after all chunks), pre-phase remediation and describe; failure
logs and never changes an outcome; not advertised ⇒ zero calls. Configuration "container
engine" row via `Web.ContainerEngineView` (async probe; hidden unless requested). No store
change. Constitution 7.3.0 (Principle III). Smoke: `scripts/container-smoke.sh engine`. See
`docs/container.md`, `docs/enforcement.md`, `docs/runbook.md`, `specs/046-docker-sidecar/`.

## User-defined volumes (feature 041, moved to the target file by 058)

Operator-declared Docker named volumes keep a target's toolchains/caches/build output across
restarts. Since feature 058 they are `[[volume]]` entries in the target's tracked `.autonomous.toml`
(the host `volumes.toml` is retired: a file at `${XDG_CONFIG_HOME:-~/.config}/autonomous/targets/<segment>/volumes.toml`
refuses `shell|console|release` with exit 2, step `host_volumes_refusal` right after the identity lookup;
`volumes --init` is refused by name). `scripts/target_file.py` validates the table in `check` (index-keyed
`volume[n].name|path|env.<VAR>|path_dirs[k]` reasons, one block with the 052 closing line) and owns
`volumes plan|show|select`; `scripts/volumes.py` is a library only (`validate`, `plan`, `overlay`, `select`;
running it exits 2). Cross-table rules: a path overlapping an `image.manager` path, and a variable set by
a manager, a capability or an earlier volume, are violations. `[[volume]]` never enters the image plan
hash (tag unchanged by a volume-only edit). Names, labels (`dev.autonomous.kind|segment|volume`) and
mounts are byte-identical to 041, so existing volumes are reused. `scripts/autonomous` creates labelled
volumes, chowns mount roots in one provisioning container, writes the `applied.compose.json` overlay
(variables, `PATH` prefix, `AUTONOMOUS_VOLUMES` JSON v1 whose `declaration` is the target file,
`AUTONOMOUS_VOLUME_PATH`); the entrypoint re-prepends the path inside `mise exec`. `volumes --target <repo>`
and `reset-cache --target <repo> [--volume n]...` read only the `[[volume]]` table (the one named 052
exception: a read-only command that reads the file); `stop --purge` still removes volumes by label and does
not read the file. Sessions inherit the container env, except the four publishing variables and the
orchestrator-only list (see Session environment isolation, 068; guarded by `session_env_inheritance_test`).
Configuration shows a "declared volumes" group via `AppliedVolumes` (parse), `VolumeUsage` (async
`du -sk -x`) and `VolumesView`; no declaration => page and start path byte-identical. Constitution 12.0.0
(Principle III limit (7)). No store change. Smoke: `scripts/container-smoke.sh volumes`.
See `docs/container.md`, `docs/runbook.md`, `specs/041-user-defined-volumes/`,
`specs/058-volumes-in-target-file/`.

## Publishing credentials (feature 048)

Host SSH agent + read-only host `gh` login replace `GH_TOKEN`-only publishing (`GH_TOKEN` stays an
optional fallback). `scripts/autonomous` resolves the agent socket per start (`--no-ssh-agent` opts out;
Docker Desktop uses `/run/host-services/ssh-auth.sock`) and adds `compose.ssh-agent.yaml` /
`compose.gh-login.yaml` (agent services only, never the engine; gh mount `:ro`). Pinned GitHub host
keys in `scripts/ssh/`. `config/runtime.exs` captures `SSH_AUTH_SOCK|GH_CONFIG_DIR|GH_TOKEN|GITHUB_TOKEN`
into `:publish_env` and deletes them from the OS env before `erlexec` starts, so no session inherits
them; `PublishAuth` (pure: `assess`, `push_mode`, `command_env`) feeds `Worktree` fetch/push and
`PullRequest` per invocation (HTTPS rewrites via `git -c`, never global config). Facade preflight
refuses with `{:publish_credential_missing, :push|:pr, reason}` (rendered by `Report`; `continue_run/1`
stays parked). Entrypoint `publish_credentials` step prints one report line and dies on an unusable
socket. Constitution 7.3.1. Smoke: `scripts/container-smoke.sh publish-credentials`. See
`docs/container.md`, `docs/enforcement.md`, `docs/runbook.md`, `specs/048-ssh-agent-git-auth/`.

## CI/CD pipeline (feature 049)

GitHub Actions + GHCR; no Mnesia/store change. `.github/workflows/ci.yml`:
jobs `compile`, `format`, `test` (composite action `.github/actions/mix-setup`: pinned, sha256-verified mise binary
installing `mise.toml`, deps/_build cache with no `restore-keys`, one clean retry), `images` (bake +
`scripts/ci/image-runtime-check.sh` on dev/release/release-any, `--network none`, nothing pushed) and
`publish` (push events only, `needs` all four, `packages: write` only here). `docker-bake.hcl`
is the single build definition (UID/GID 1000 only; the published flavor was replaced by the minimal base in 057; never Android,
`--apt` or version pins; the one build arg left is `DOCKER_VERSION`, for the engine stage, feature 064). `scripts/ci/registry.py` (stdlib: `version`, `tags`,
`retention`), `scripts/ci/publish-images.sh` (two waves: immutable tags, then `edge`/`latest`;
`published|kept|refused|failed`), `.github/workflows/retention.yml` (daily, `dry_run` default
`true`, only `sha-…`-only versions older than 30 d). Only GitHub-owned `actions/*` (pinned by SHA, `action-pins.md`; the org allowlist rejects third-party ones); no `pull_request_target`, no secret beyond
`GITHUB_TOKEN`. Guard tests (hermetic, default suite): `ci_workflow_guard_test`,
`ci_bake_guard_test`, `ci_registry_py_test`, `image_runtime_check_cli_test`,
`publish_images_cli_test`, `container_published_cli_test`.

`scripts/autonomous release --published <ref>` (`X.Y.Z|edge|latest|sha-<12 hex>`; registry
`AUTONOMOUS_REGISTRY`, default `ghcr.io/rzcastilho`) pulls instead of building. Checks run
before any container/network/volume: command (79: not `release`), grammar (2), host not root (80; any other UID/GID since 050), `docker pull` (81 not
found, 82 denied, else 1), image label `dev.autonomous.identity=any` (80 only for a pre-050 reference
off 1000:1000). Overlays `compose.published.yaml`
(+ `compose.published-engine.yaml` with `docker = true`), `--no-build --pull never`; on console ready
`~/.autonomous/published-release` is written atomically. `identity_image` (`stop|port|viewer|
remote|rpc`): local dev, local release, recorded reference, else exit 5 (`remote`/`rpc` skip dev).
Without the flag every argv is byte-identical (asserted against `StubDocker`). The wrapper
never reads or passes **image** registry credentials (package-registry tokens are feature 060). See `docs/container.md`, `docs/runbook.md`,
`specs/049-ci-cd-pipeline/`.

## Minimal published base (feature 057)

The published `autonomous-release` image is the minimal base: no browser, display stack, Android SDK,
container client, `sudo` or `mise`. `docker-bake.hcl` `_published` args are `UID`/`GID` only; the
`dev.autonomous.variants` label is gone, as is the publish-summary variants step. New
`scripts/ci/image-runtime-check.sh minimal release|release-any` step (8 absence/presence groups);
`browsers|display|viewer` run on the `fixture` kind only, and `start` sets `AUTONOMOUS_DISPLAY_VIEWER`
only for `fixture`. Capabilities come from `[image.capabilities]` in `.autonomous.toml` (055); since
064 the local `dev`/`release` bases are the same minimal base. No
`lib/` or store change. See `docs/container.md`, `docs/runbook.md`,
`specs/057-minimal-published-base/`.

## Retired build flags (feature 064)

`--web`, `--desktop`, `--android`, `--docker` and `--apt` (and `PLAYWRIGHT_VERSION` for `build`) are
refused with exit 2 on `build|shell|console|release`, with or without `--published`, before any docker
call, naming the `.autonomous.toml` key that replaces each (`image.capabilities.<name>`, `image.apt`;
`--agent-root` from 063 is checked first; any other command keeps `unknown option`). The exit-79
build-only rule is gone: 79 is now only `--published` with a command other than `release`. The Dockerfile
`base` stage has no capability block, extra-package block, `WITH_*`/`EXTRA_APT_PACKAGES`/`PLAYWRIGHT_*`/
`ANDROID_*`/compose/buildx ARG, nor `/etc/autonomous/apt-packages` or `container-engine` record; the only
ARG left for docker is the global `DOCKER_VERSION` (engine stage tag), guarded equal to
`scripts/capabilities/docker.sh` (`capability_recipes_test`, FR-015b). Recipes under
`scripts/capabilities/` are the single pin source; 064 changes none except `android.sh`, which gains
`libxext6` (the emulator failed to start without it), so existing `android = true` targets rebuild once
(they feed the image hash); stale comments in them are accepted. `with_docker` follows the file's `docker = true` alone; `build`
never builds the engine image (a start does, on demand). `compose.yaml` interpolates none of the removed
inputs. Guards: `retired_build_flags_guard_test`, `container_build_options_test`,
`ci_bake_guard_test`. Smoke: `scripts/container-smoke.sh retired-flags` (every other smoke hook declares
capabilities in a fixture file). Constitution 17.0.0 (Principle III). No store change.
See `docs/container.md`, `docs/runbook.md`, `specs/064-retire-build-flags/`.

## Published runtime identity (feature 050)

Published images run under any non-root host UID/GID (spec 049's 1000:1000-only refusal is
superseded). Images are still built for 1000:1000 (labels `dev.autonomous.uid|gid` stay `1000`) and
add `dev.autonomous.identity=any`. Entrypoint step `account_identity` (first) generates
`/tmp/autonomous-nss/{passwd,group}` and activates `libnss_wrapper` only when the UID has no account
entry (no-op on local builds and 1000); `/home/autonomous` and `/app/tmp` are `1777`, `/app` is
world-readable. `docker = true`: `compose.published-engine.yaml` starts the sidecar as root through
`scripts/engine-identity.sh` (re-creates `rootless` with the operator's ids, chowns the storage root
only when empty, drops via `su-exec`); `engine` stays the only privileged service and `compose.engine.yaml`
is untouched. CI `images` also runs `release-any` (`AUTONOMOUS_CHECK_ANY_IDENTITY`, default `1003:1004`)
plus `identity` and `worktree` steps. No `lib/` or store change. See `docs/container.md`,
`docs/runbook.md`, `specs/050-published-runtime-uid/`.

## Toolchain — read first

Run every Elixir command through mise; the plain shell PATH is a stale global
Elixir 1.19.5, while this repo pins **1.20.2-otp-28** in `mise.toml`:

```bash
mise exec -- mix test          # NOT: mix test
mise exec -- iex -S mix
mise exec -- mix compile
```

`warnings_as_errors` is on — a warning fails the build. `mise.toml` also pins
Erlang/OTP **28.5.0.6** alongside Elixir. On a fresh checkout mise refuses the
file ("Config files in …/mise.toml are not trusted") and every `mise exec`
fails — review it, then `mise trust mise.toml` once; the first run installs the
pinned Erlang.

## Commands

```bash
mise exec -- mix deps.get
mise exec -- mix compile
mise exec -- mix test                                   # full suite
mise exec -- mix test --cover                           # coverage (target >90% on core)
mise exec -- mix test test/autonomous/pipeline_test.exs        # one file
mise exec -- mix test test/autonomous/pipeline_test.exs:42     # one test by line
mise exec -- mix test --include integration             # opt-in real-harness tests (Phase 2+)
```

Prefix git/gh/etc. with `rtk` per the global RTK convention (e.g. `rtk git status`).

## Architecture

The design deliberately isolates all fast-moving external contracts so the pure
logic never depends on guesses.

**Pure core (Phase 1, `lib/autonomous/`)** — no CLI/harness/Jido
dependency, fully unit-testable:

- `Feature` — the work-unit struct + lifecycle status (`:pending → :running →`
  terminal `:done | :escalated | :halted | :failed`, plus `:never_started` for
  a feature still `:pending` when a run ends). No `prereqs` field. Carries
  `number` (parsed from the `NNN` filename prefix, compared numerically — `002`
  and `0002` collide), `group` (`:backlog | :ad_hoc`), `created_at`
  (non-nil only for `:ad_hoc`), and `spec_number` (feature 022) — a
  repo-monotonic id distinct from `number`, `nil` until allocated. `number`
  keeps every job it already had (store key, operator label, breakdown
  filename, release ordering); `spec_number`, via `spec_id/1` (falls back to
  `number`'s `id` string when unallocated) and `spec_label/1` (`nil` when
  unallocated, for operator surfaces), governs only the spec directory, the
  branch name, and artifact resolution.
- `Config` — typed accessors over `config :autonomous`. Model routing
  uses **CLI aliases** (`opus`/`sonnet`) — the ACP adapter resolves them; pin
  reproducibility via `ANTHROPIC_DEFAULT_*_MODEL` env (also what prices them, 065). `model_for/1` raises on an unrouted phase.
- `Pipeline` — the pure phase transition table. `next/3` is the whole decision
  surface: advance, or divert via the **clarify gate** (`## NEEDS HUMAN` →
  `:escalated`) or **analyze gate** (Critical finding → `:halted`; High →
  `:escalated` when the run's severity threshold is High or lower — either,
  **unless** the loop exhausted its attempts on that finding and the run's
  exhaustion policy is `:proceed`, in which case it advances instead). The
  clarify gate escalates `## NEEDS HUMAN` unconditionally, which is why a run
  configured with `:proceed` still stops there — its one knob (feature 029,
  `interactive_clarify`, off by default) only changes *how* it stops: on, the
  feature waits in a new non-terminal `:awaiting_answers` state instead of
  escalating outright, bounded by an answer timeout and a max-round count,
  and falls back to today's unconditional escalate-and-park on timeout,
  exhausted rounds, or supersession drain — off, the gate is
  byte-identical to before 029. The analyze gate is threshold-governed as of
  constitution 2.0.0: one knob (`auto_remediation_threshold`, signalled as
  `gate_threshold`, default `:high`) decides both when auto-remediation runs
  and when the gate diverts, so a run pinned to `:critical` advances past a
  High finding instead of escalating. Constitution 3.0.0 (feature 021) adds a
  second knob, `auto_remediation_exhaustion_policy` (signalled as
  `:exhaustion_policy`, default `:escalate`), consulted only on the exhaustion
  branch — with the loop absent or `:escalate` chosen the gate is
  byte-identical to before 021. Constitution 4.0.0 brings **Critical** under
  that same policy: no threshold can reach it (Critical is the ceiling of the
  severity order), and only an exhausted loop plus an explicit `:proceed`
  advances past one — every default run still halts. Two further gates close the
  "successful transcript, empty tree" class: the **artifact gate** now reads
  substance, not just existence (`ArtifactSubstance` — `setup-plan.sh` copies
  `plan-template.md` into place before the model writes anything, so an
  untouched template used to pass as a plan and the emptiness surfaced a phase
  later from `tasks`), and the **incomplete-session gate** fails a phase whose
  session reported success with tool calls still unreturned
  (`PhaseResult.outstanding_work?/1` — headless, ending the turn ends the
  session, so a model "waiting on subagents" never finishes). Both are retried
  once by `PhaseStep` before the feature fails; a plainly missing artifact is
  not. A fourth gate, the **branch-drift gate** (feature 027), fails a phase
  whose session ends off the orchestrator's branch (`BranchGuard.check/2`) —
  checked first, ahead of the incomplete-session gate, and never retried
  (`PhaseStep.retry_reason/1` short-circuits on it). Gate signals are extracted
  upstream and passed in, keeping this module side-effect free. `Pipeline`
  still sees exactly one `:analyze` outcome per feature run.
- `Severity` / `Remediation` (feature 017; exhaustion policy, feature 021) — a
  bounded, switchable **auto-remediation loop** sits strictly *below* the
  analyze gate, inside the `:analyze` step: when analyze reports findings at
  or above a configured severity threshold (default High), a corrective step
  runs against them verbatim and analyze re-runs, up to a per-run attempt
  limit (default 2) before the gate ever decides. `Severity` is the pure
  `:low < :medium < :high < :critical` order; `Remediation.next/2` is the
  loop's own decision table (remediate / gate / halt / fail), the direct
  analogue of `Pipeline.next/3`. On exhaustion the gate decides from the
  **final** analyze run under the rules above *and* the run's
  `exhaustion_policy` — `:escalate` (default) reproduces today's outcome
  byte-for-byte; `:proceed` advances the feature past a residual High finding
  instead of escalating, and `Remediation.exhaustion_advance/2` records what
  it advanced past (an `advanced_with_findings` annotation on
  `speckit_feature_run`, schema v4) so the run's report, the console
  (`RunDetailLive`'s `data-advanced-with-findings` block), and the feature's
  PR body (`Remediation.pr_note/1`) all surface it to a human reviewer — the
  advance is never a new terminal status, only a decoration on `:done`.
  Disabling the loop, or leaving the policy at `:escalate`, restores today's
  fail-fast behaviour byte-for-byte. Every attempt is Ledger-accounted and
  individually recorded — see `specs/017-analyze-auto-remediation/` (the loop), and
  `specs/021-analyze-exhaustion-policy/` (the policy).
- `Ledger` — cost accumulator `GenServer` (feature 039): `record/3`,
  `spent/1`, `restore/2`, `snapshot/1 → %{committed: float}`. No budget, no
  reservation, no breaker — cost is informational and never stops a run.
- `Release` — pure single-run policy: `next/3` takes features, statuses, and a
  `blocked?` flag (persistence unwritable) and returns `{:release, feature} |
  :none | {:stopped, id, status}`. One-feature-at-a-time is structural, not a
  configured cap: any `:running` feature ⇒ `:none`; `blocked?` ⇒ `:none`
  (drain-don't-kill lives in the Coordinator); any non-`:done` terminal
  feature ⇒ `{:stopped, id, status}`, which is what lets the Coordinator tell
  "the chain broke here" from "nothing left to release" — both used to be an
  empty wave. `order/1` is the total order every release walks: numbered
  backlog features ascending by `number`, then the `:ad_hoc` group ascending
  by `{created_at, number}`. No `cap` parameter anywhere.
- `Backlog` — parses the target's `specs/autonomous/breakdown/<package>/NNN-slug.md`
  files (`docs/breakdown/` is the legacy pre-012 fallback), sorts them by
  `number` ascending. A `## Prerequisites` section is inert prose — ordering
  has exactly one input, the filename's `NNN`. Gaps in numbering are legal.
  **Fails loudly** at load only on `Backlog.DuplicateNumberError` — two files
  whose numbers are numerically equal (`002` vs `0002`).

**Harness boundary (feature 065: `jido_harness` v3 over ACP).** `docs/harness-contract.md`
records the *observed* contract. `lib/autonomous/harness.ex` is the only module that names
`Jido.Harness` (guard `harness_boundary_guard_test`; `grep -rlE 'Jido\.Harness|Jido\.Claude|ClaudeAgentSDK' lib/`
returns only it). Key facts:

- `Harness.session/2` drives the Session API (`Session.start(:claude, …, owner: self())`,
  `send_message`, lazy event stream, `Session.close/1`) because only it lets the orchestrator answer
  permission requests. `Harness.Events` translates ACP updates into the normalized events everything
  downstream folds (`:session_started`, `:output_text_delta`, `:tool_call`, `:tool_result`, `:usage`,
  `:session_completed`, `:session_failed`, `:stderr`); `PhaseResult.reduce/1` folds those, never
  `Jido.Harness.Event`.
- The request is `SessionRequest` (`prompt`, `cwd`, `model`, `env`, `deadline_ms`, `phase`); `Harness.v3_request/1`
  sends only `cwd`, `model`, `env`, `env_mode: :overlay`, `approval_timeout_ms`. No `permission_mode`,
  `allowed_tools`, `max_turns` or `--settings`: the Claude provider refuses or lacks them.
- `Harness.Permission` is the permission responder: approve everything except `Agent Task ScheduleWakeup Monitor`
  (headless exclusions). A subagent spawn raises no request on `claude-agent-acp` 0.70.0, so the prompt rule remains.
- **Turn limit retired.** `implement_max_turns` is refused on every surface (`RunDefaults`, `target_file.py`,
  boot); a chunk is bounded by its wall-clock deadline.
- **Cost kinds.** `Cost.for_phase/3` returns `{usd, :actual | :tokens | :estimate}` (reported, tokens × `model_prices`
  keyed by full model id, per-phase estimate). The Ledger splits spend by kind; Run Detail `data-cost-kind`.
- ACP frame limit 16 MiB (`config :jido_harness, :acp_max_frame_bytes`); `claude-agent-acp` is installed in every image
  (`acp_adapter` entrypoint step, `acp_adapter_pin_test`).
- Providers are not auto-discovered by this repo; none is registered in `config/config.exs`. Tests use
  `Autonomous.FakeAcp` (`test/support/fake_acp.ex`, `fake_acp_agent.py`, contract in
  `specs/065-harness-contract-v3/contracts/fake-acp-agent.md`): scenario `sessions` (launch order), `rules` (prompt
  match), steps `phase_artifacts`, `write_file`, `append_file`, `shell`, `check_off`. Tests that run a session with no
  worktree must pin `:repo` to a scratch dir — `phase_artifacts` writes into the session cwd. A test that overrides
  `:jido_harness` app env must delete a key it found unset, never restore `nil`.

`jido_harness` is **not on Hex** — pinned to a GitHub SHA in `mix.exs` with `override: true`
(plus `zoi ~> 0.19` override). `jido_claude`, `claude_agent_sdk`, `external_runtime_transport` and hex
`erlexec` are gone. Re-check Hex monthly; bump the SHA deliberately and re-run
`mise exec -- mix test --include integration test/integration/harness_contract_test.exs`.

**Console (Phase 8, feature 020 reconciliation).** A Phoenix LiveView operator
console (`lib/autonomous/web/`) — Mission Control, Pipeline Chain,
Escalations, Runs/Run Detail, Transcripts, Trigger, Configuration — served
alongside the control plane, hand-authored CSS with no Node/npm/bundler
(constitution Technology Stack → Frontend). Every color, radius, font-size,
and spacing literal lives once, in `priv/static/assets/console.css`'s single
`:root` token block, governed by `docs/design-constitution.md` (constitution
2.2.0 Principle VII / Operator Surface Design); status color travels from
Elixir as a `data-status` name only, never a value (`CoreComponents.status_class/1`).
`test/support/design_contract.ex` is a pure mechanical guard in the default
test suite (`design_contract_test.exs`) that fails loud, naming file and line,
if a color/radius/font-size/spacing literal, a duplicated status value, an
unlisted keyframe, or a prohibited inline style returns —
`specs/020-reconcile-console-design/compliance-inventory.md` records the
judgment calls (mono-vs-sans role, recovery-path ranking, empty-state wording,
…) the guard cannot decide.
Feature 033 (console UX polish) amends three tokens (`--text-faint`,
`--pending`, `--blocked`) to meet WCAG contrast, adds guard rules `G-contrast`
(no `--accent` as text; token pairs meet minimum ratio), `G-input` (form
controls use the shared class and `--border-input`), `G-breakpoint` (one
narrow-screen breakpoint) and `G-inspect` (no raw `inspect/1` in console
markup), and moves view logic into pure modules: `ConfigDiff`,
`RunSettingsView`, `RunStateView`, `StartConfirm`, `TranscriptMarkup`.

**Observability (Phase 6).** `FeatureRunner` wraps each phase in
`:telemetry.span([:speckit, :phase], …)` (start/stop/exception) and emits
`[:speckit, :feature, :terminal]`; `Telemetry.attach_default_logger/0` logs them.
Session conversations are written under `transcript_root` (`ConversationFile`, see
Live agent conversation below), never into the worktree.
`Coordinator` tracks per-feature start times; `Report.format_status/1` renders
the snapshot as an iex table (`Autonomous.print_status/0`).
**Console resilience (feature 038).** `ConsoleProjection` never blocks on the
Coordinator: the reconcile probe runs in a `Task` through the exit-safe
`CoordinatorProbe`, so a slow run controller is a missed refresh, not a crash.
A miss keeps the feed and last-known status (`last_known/1`); from the second
consecutive miss (`ConsoleDelay`) Mission Control shows a delayed-status line.
On every start the projection rebuilds feed and slices from the durable run
record (`ConsoleHistory`, deduped against queued live events via `rebuilt_keys`).
See `docs/runbook.md`.
**Live agent conversation (feature 040).** Every session — phase, implement chunk,
auto-remediation, remediation, PR describe — is recorded in full. `Conversation.open/2`
(from `ConversationSite` wrappers at each `Harness.session` site; guarded by
`conversation_coverage_test`) starts a `ConversationRecorder` under `ConversationSup`; `Harness`
sends it each normalized event with a bare `send/2` (065: `:recorder` option; never awaits, so the session
is unaffected). Since 065 the file is format 3 (formats 1/2 still read, ≥4 refused): normalized events,
no raw CLI frames. The recorder
masks credentials (`CredentialMask`), keeps a 500-entry `ConversationWindow`, appends to
the owner-only `speckit.conversation` file (`ConversationFile`, under `transcript_root`)
and broadcasts to `/live`. `close/2` returns a `ConversationRef` stored on the attempt
(`conversations`, store schema v8; capture status `captured | partial | not_captured`).
Transcripts/Run Detail read the file back via `ConversationRows`; pre-040 attempts fall
back to the final-text transcript. Constitution 7.1.0. See `docs/runbook.md`,
`specs/040-live-agent-conversation/`.
**Classified conversation output (feature 042).** Display-only (no stored change): `ConversationClass`
places every entry as row and/or signal; `ConversationRows` builds blocks (call + nested 5-line result,
folded prompt/thinking, markers, divider); `ToolSummary` renders `Tool(summary)`; `SessionStatus` folds
signals into the sticky status line and header fields (seeded on join via `ConversationFile.fold/4` and
`Conversation.file_path/1`, `≥` when only the window is available). `frames=all` / `toggle_frames`
restores every frame. `specs/042-classify-conversation-output/`.
**Recorder gaps closed (feature 043).** Conversation file format v2 (v1 still read, ≥3 refused):
`ConversationEntry` stores error-result text (`is_error`/`error`), new `:usage` entries from
`message_start`/`message_delta` stream events, `:stderr` entries and `parent_tool_use_id`. (065: the harness forwards agent stderr as `:stderr` events); `StderrBound` (pure) keeps head/tail
(`Config.conversation_stderr_head/tail`, 1,000 each) and the recorder emits a dropped-count notice before `:end`.
`SessionStatus` folds usage into the `in/out` token figure and turns a `done` chip `failed` on an error result.
No store change. `specs/043-close-recorder-gaps/`.
**Mission Control polish (feature 045).** `MissionControlLive` gains a `telemetry_hidden?` assign
(`telemetry_hide|show|restore` events; the `TelemetryPref` JS hook persists `autonomous.mc.telemetry` in
`localStorage`, `push_event "telemetry_pref"`). Embedded `ConversationLive` renders badge + header + status footer +
`a.btn-secondary.btn-compact.conv-open-full` only (no rows/toggles; `/live` markup unchanged). Backlog table wrapped in
`.backlog-scroll` with `.cell-truncate`; `live_sessions` assign and the row `live session` link removed (the
`:conversation_opened|closed` clause stays as a no-op). Two layout tokens added (`--cell-truncate-max`,
`--phase-strip-min`). No store change. `specs/045-mission-control-polish/`.
`Autonomous.resolve/1` frees a kept worktree so a human-resolved feature
re-runs on its existing branch (`Worktree.create` reuses an existing branch).
`Autonomous.resume/2` is the shipped checkpoint-driven restart path —
resumes a halted/escalated feature at its checkpointed phase (or an earlier
`:from` phase), optionally injecting operator `:prompt` guidance — for the local,
single-phase-fix case; `resolve/1` remains the tool when upstream artifacts must
be regenerated or the checkpoint is missing/corrupt. Operator flow:
`docs/runbook.md`.

**Enforcement (feature 039: one behaviour, container-bounded).** Containment
profiles (`strict`/`permissive`, feature 030) and the `scope_guard.py`
PreToolUse hook are gone. Every phase, remediation and describe session is answered by the 065 permission responder
(everything approved except the headless exclusions `Agent Task ScheduleWakeup Monitor`); the launch env carries shell timeouts (no agent-root markers since 063) and no `AUTONOMOUS_ORCHESTRATED`/`AUTONOMOUS_CONTAINMENT_PROFILE`.
The container (`scripts/autonomous`, `docs/container.md`) is the boundary;
a start outside it logs `RuntimeNotice.container_warning/1` and proceeds.
There is **no target-repo pack** any more (below). `TargetPreflight.verify/2` (no `:profile`
option) runs on every run, resume, continue and `run_spec/2`: Spec Kit skills, a real
committed constitution, a push remote — nothing else under `.claude/` is read. `budget_usd`/`containment_profile` (start/continue options, app
env, `AUTONOMOUS_BUDGET_USD`/`AUTONOMOUS_CONTAINMENT_PROFILE`, `LiveConfig`)
are refused naming the key. Pre-039 records (settings with those keys,
`{:needs_human, :breaker}`, clarify `:breaker` rounds, `{:untrusted_workspace,
…}`) still load and render; nothing reinstates the old behaviour.
Constitution 7.0.0. See `docs/enforcement.md`, `specs/039-remove-budget-strict-profile/`.

**Control plane (Phase 4).** `Autonomous.run/1` (facade) loads the
backlog and starts a per-run `Coordinator`; `status/0` reports it. The
`Coordinator` is a **plain GenServer** (deliberate deviation from the plan's
"Jido agent" — it supervises Task-based runners reacting to async finish
notifications; a Jido agent would push spawning into action bodies). It holds
features/statuses/in-flight (never more than one), releases the next feature in
`Release.order/1` via `Release.next/3`, and on drain emits a final report
(`done`/`escalated`/`halted`/`failed`/`not_started`/`stopped_by`/`spend`). No
`cap` field, no `set_cap/2` — how many features run at once is a structural
property, not a live-tunable one. When `Release.next/3` returns
`{:stopped, id, status}` with nothing in flight, the Coordinator parks the run
(`Store.Writer.park_run/2`) instead of draining silently, recording
`stopped_by`. Runner spawning is an **injected seam** (`:runner`) so the
release logic is unit-tested without CLI/worktrees; the facade supplies
the real runner. Spend never blocks a release (039); the only `blocked?`
input is an unwritable store. App tree: see `lib/autonomous/application.ex`; the Coordinator is
per-run. A parked run refuses new work for that repository until an operator
resolves it with an explicit `:continue` or `:end` decision
(`Autonomous.continue_run/1` / `end_run/1`) — see `docs/runbook.md`.
**Atomic continue (feature 035).** `continue_run/1` no longer flips the run
`:in_flight` up front: it passes a `:continue_parked` snapshot to `resume/2`,
runs every refusal check (including `preflight_stacked/1`: `TargetPreflight.verify/2` and
`PublishAuth` preflight) against
the still-parked run, and only then calls `Writer.continue_run/1` — just
before `start_stack_tracker/2` and the Coordinator start — so a refused
continue leaves the run `:parked`, byte-identical, with nothing running and the
same reason term. Reconcile corrections are deferred (`Recovery.plan_run/2`
then `Recovery.apply_corrections/3` after the flip). A start failure re-parks
(`Writer.repark_run/2`); if that also fails the call returns
`{:continue_restore_failed, reason, restore_error}` and annotates the run
(`speckit_run.continue_restore_failure`, store schema v7, cleared by a
successful start or `end_run/1`; shown in Run Detail). The concurrent-continue
loser gets `{:error, :not_parked}` before any process side effect.
**Supersession drain (Phase 8, feature 026).** Stopping a prior run's
Coordinator never touched the `RunnerSup` task actually driving a feature — a
live `claude` session, mid-worktree-write — so a fresh `run/1` could release
the same feature into the same worktree while the old session was still
writing (incident `r000002`). Every `RunnerSup` child now registers itself
(as its first act, via `Workers.spawn/3`) in `Autonomous.WorkerRegistry`
(`Registry`, `keys: :duplicate`, keyed by repository), started under the app
supervisor before `RunnerSup` alongside `Autonomous.Workers` (the
process-layer module owning that registration plus a public ETS
drain-request table). `Workers.drain_requested?/0` is the boundary predicate
every session-driving site (phase, chunk, remediation) consults at its
boundary — drain-don't-kill discipline, never `Process.exit/2`. A fresh `run/1` stops the prior
Coordinator, then `Workers.drain/1`s the repository's registered workers
(bounded by each worker's own session deadline + grace, `Workers.Bound`), and
only then supersedes the prior record — a drain timeout starts nothing
(`{:error, {:drain_timeout, stuck}}`), leaving the prior run's record
untouched. `guard_active_run/1` (behind `continue_run/1`/`resume/2`/
`resume_run/1`) treats a live registered worker as an active run too, even
with no live Coordinator; `:force` drains rather than bypasses.
`Autonomous.workers/0,1` is the read-only "what's in flight"
surface. See `specs/026-drain-superseded-runner/` and `docs/runbook.md`.

**Publish integrity (feature 027).** A 2026-09-23 incident chained two failures
past each other: a backlog feature's publish silently didn't stop the chain,
and a session that drifted off its checked-out branch went undetected, so a
downstream feature stacked onto a base that never existed on the real branch.
Three fixes close it. **US1** normalizes every real-publisher failure
(`Worktree.commits_beyond/3` catches an empty branch before any push/`gh`
call; a failed `git push`; a failed `gh pr create`) to
`{:publish_failed, kind, detail}`; for a backlog feature this **parks the run**
exactly like any other non-done terminal (`stopped_by` names the feature, the
stack is not advanced onto it), while an ad-hoc feature's publish failure
still just logs and finishes `:done`. `resume/2`/`continue_run/1` on a
publish-failed feature is a dedicated **publish-only route** — zero phase
re-runs, skips the publisher entirely if a `pr_url` was already recorded.
**US2** is the branch-drift gate described under `Pipeline` above, applied
identically at every session-driving site (`RunFeaturePhase`,
`RunAutoRemediation`, `RunRemediation`, and `ChunkRunner`/`Chunking` for
implement chunks) — `FeatureRunner` writes no commit on a drift terminal,
only `keep_for_inspection/1`, so neither branch is corrupted further. **US3**
mitigates the common case: the `specify` prompt now pins
`GIT_BRANCH_NAME=<Worktree.branch_name/1>` with reuse semantics, so a target
carrying spec-tooling git extensions reuses the orchestrator's branch instead
of inventing one — US2's gate is the backstop if a model ignores the pin.
`PublishOutcome.describe/1` is the single human-facing renderer for both
`:publish_failed` and `:branch_drift` reasons, used by `Report.format_reason/1`
and every console surface. See `docs/runbook.md`.

**Feature vertical (Phase 3).** `Worktree` manages per-feature git worktrees
(`feature/NNN-slug`), asserting the committed `.specify/`/`.claude/` scaffold
travelled in; **never** run `specify init` inside a worktree. `FeatureAgent` is a
Jido agent that passively holds one feature's run state; `FeatureRunner` drives
it synchronously via `AgentServer.call/3` — one `"phase.run"` signal per phase —
reads the returned agent's `last_outcome`/`last_signals`, applies
`Pipeline.next/3`, and on a terminal state finalizes status, removes the worktree
on `:done` (keeps it otherwise for post-mortem), and notifies. Actions
(`InitFeature`, `RunFeaturePhase`, `FinalizeFeature`) return `{:ok, state_update}`
maps that merge into agent state. Agents run `register_global: false` until the
app's Jido instance exists (Phase 4).

## No target pack (feature 044 retired)

The orchestrator writes no file into a target or its worktrees and reads one configuration
file from the target checkout, `.autonomous.toml` (feature 052, below): sessions get the permission responder and their shell
timeouts from the request env (`PhaseRequest`, 065: no inline `--settings`). A settings
file is not a way to customize session permissions. Gone: the marker
`.claude/autonomous-pack.json` and its contract, the supplied `.claude/settings.local.json`
and `info/exclude` block, `TargetPack.supply/1` / `source/1` / `contract/0` /
`check_pack_contract/2`, `Worktree`'s `:supply_pack` option, `Web.PackView` and the
Configuration "target pack" row, and the legacy preflight checks (marker contract,
`scope_guard.py` hook/file, `permissions.deny`, tracked `settings.local.json`, non-object
`settings.json`). Whatever a target commits under `.claude/` besides skills is not inspected
— a pre-039 hook or deny list is no longer refused. Leftovers from earlier releases are
ignored, never cleaned up. `Report.format_reason/1` still renders `{:pack_outdated, …}`,
`{:pack_local_tracked, …}`, `{:pack_supply, …}` and `{:invalid_settings, …}` for older
records. `TargetPack.install/2`, `local_settings/2` and the `priv/target_pack/` templates are
gone too. What is left, `verify/2`, lives in `TargetPreflight` (renamed from `TargetPack`; a
constitution still carrying the old `AUTONOMOUS_TEMPLATE` marker is refused).
`Worktree.@scaffold_files` is gone (scaffold = `.specify`, `.claude/skills`). No store change.
Constitution 8.0.0 (superseded by 9.0.0 for the one-file rule). See `docs/enforcement.md`, `docs/runbook.md`.

## Target file (feature 052)

`shell|console|release` read exactly one file from the operator's `--target` checkout:
`.autonomous.toml` (never a feature worktree, never any other file). Absent ⇒ wrapper exit **83**
before any container/network/volume/pull (`autonomous: <target> has no .autonomous.toml; create it
with: scripts/autonomous init --target <target>`, feature 061 below). Present ⇒
`scripts/target_file.py check --repo <target>` (stdlib, python >= 3.11 `tomllib`, else exit 2)
validates `version = 1` and every table, collects **all** violations, exits 2 with the closing
line `nothing was started; fix .autonomous.toml and retry`. Once valid, one warning per file that
differs from `HEAD` (`.autonomous.toml` and manager `files` entries); warnings never change the
exit code. `build|stop|port|viewer|remote|rpc|test` never read it; `volumes` and `reset-cache` read only its
`[[volume]]` table (058). Start order:
options/grammar (2, 79) → compose (3) → `resolve_target` → root identity for `--published` (80)
→ target file (83/2) → pull/label or `require_image`. No `lib/` or store change.
Constitution 9.0.0 (Principle III: one file, operator checkout only, refusal when absent, no writes
except operator-invoked `init` as a PR). Tests: `target_file_py_test`, `target_file_apt_grammar_test`,
`container_target_file_cli_test`. See `docs/container.md`, `docs/runbook.md`, `docs/enforcement.md`,
`specs/052-target-file-start-refusal/`.

## Init generates the target file (feature 061)

`scripts/autonomous init --target <repo>` (only `--with-login`, `--no-ssh-agent` besides) has an agent write
the first `.autonomous.toml` as one commit on branch `autonomous-init` of the worktree
`<state_root>/worktrees/<segment>/init`, forked from `<remote>/<base>` after a bounded fetch. Refusals before
anything exists: 86 (file already in the checkout, no docker call), 87 (`flock -n` on `init.lock`, or a
leftover branch/worktree), 88 (no remote / fetch / base missing); 89 = no proven file (session failed, a
check failed twice, commit failed, interrupt; worktree kept). Flow: wrapper → one-off `init-session`
container (`Init.Cli` → `Init.Prepare` + `Init.Session`, only `Init.Runtime`'s session stack, never the
application/store/endpoint; no publishing credential) → host `scripts/target_init.py`
(`snapshot|scope|feedback|commit|report|field|header|session`, git hardened with `core.fsmonitor=false`,
`core.hooksPath=/dev/null`): check 1 only `.autonomous.toml` changed (incl. git control files), check 2
`target_file.py check`, check 3 `target_image.py ensure`; one retry feeds the first failing check back
(`PhaseRequest.build_init/1`, `priv/prompts/init*.md`); commit only after all three, exactly one path.
Model is the `:init` route (Opus); `run.models.init` is refused on both validators (no routed phase). The
orchestrator infers nothing from the target (`init_no_inference_guard_test`); `init_schema_parity_test`
keeps `priv/prompts/init_schema.md` equal to the validator's key sets. Every attempt's conversation is
recorded and printed (`result.json` `conversations`, summed `cost_usd`); no run record exists afterwards. Constitution 14.0.0 (Principle III). Tests: `container_init_cli_test`,
`container_init_session_step_test`, `target_init_py_test`, `init/*_test`, `init_no_inference_guard_test`, `init_schema_parity_test`. Smoke:
`scripts/container-smoke.sh init`. See `docs/runbook.md`, `docs/container.md`, `docs/enforcement.md`,
`specs/061-init-generates-target-file/`.

**Feature 062 (init opens the pull request).** After the commit the wrapper writes the body
(`target_init.py body`, steps 15a), runs a third session-less `init-session` container (step 16,
`Init.Publish`: `Worktree.push_new/3`, `PullRequest.open/3`, never `--force`), removes the worktree (17) and
reports the URL (18). New exits: 90 missing publishing credential (`Init.Prepare` step 0, before fetch),
91 publish failed after a proven commit (branch/worktree kept, hand-publish commands printed),
92 open PR from `autonomous-init` exists (`PullRequest.open_from/3`); a remote `autonomous-init` with no open
PR ⇒ 87 (`Worktree.remote_branch?/3`); 86/87/88/90/92 remove the run's state dir. The credential never
reaches the agent session. Constitution 15.0.0 (Principle III). Smoke:
`SMOKE_AGENT=1 AUTONOMOUS_INIT_PR_SMOKE_REPO=<owner/repo> scripts/container-smoke.sh init-pr`.
`specs/062-init-opens-pull-request/`.

## Target image build (feature 053)

Every `shell|console|release` start builds (or reuses) an image from `.autonomous.toml` `[image]`:
`scripts/target_image.py ensure --repo --segment --base --state-root` (stdlib, python >= 3.11; tag on
stdout, every human line on stderr). Tag `autonomous-target-<segment>:<hash16>` from generator version,
base image ID, normalized `[image]` and manager `files` bytes; labels carry four category digests for
the "what changed" line. Fixed argv (`docker build --progress=plain`, no secret/ssh/build-arg/mount/network),
context = Dockerfile + step table + declared files, per-segment `flock` (`build.lock`), log at
`~/.autonomous/target-images/<segment>/build.log`, failure = exit **84** (step, 40-line tail, log path;
nothing started, no image removed), post-build cleanup of the segment's unused older images, `stop --purge`
removes them all. `compose.target-image.yaml` (`AUTONOMOUS_TARGET_IMAGE`) follows `compose.published.yaml`;
the exit-75 live check runs before and after the build. Pure `SessionPath.prefixed/1` puts the volume,
then manager (`AUTONOMOUS_TARGET_PATH`) dirs first in each session's launch env `PATH` (wired in
`PhaseRequest.session_metadata/1`; `--settings` untouched); entrypoint step `target_path_strip` (first,
smoke hook `target-path`) keeps them out of the VM and helpers. No store change, no file
written into a target. Constitution 10.0.0. Tests: `target_image_py_test`, `container_target_image_cli_test`,
`container_target_path_step_test`, `session_path_test`, `session_env_inheritance_test` (`StubDocker`
gained the 053 options). Smoke: `scripts/container-smoke.sh target-image`. See `docs/container.md`,
`docs/runbook.md`, `docs/enforcement.md`, `specs/053-target-image-build/`.

## Manager env before its steps (feature 073)

`scripts/target_image.py generate/4` emits a manager's `ENV <env>` and `ENV PATH="<path>:${PATH}"` before
its `install`, so a self-installing manager (`mise` into a `path` directory) finds its binary and variables
in its own `install` and `run`. Both lines stay uncounted and unprinted; the final image environment is
unchanged (research R2). Generator version `G = 2` forces one rebuild per target
(`building (changed: image recipe)`). No store change (schema stays v14), no constitution change. Tests:
`target_image_py_test`. See `docs/container.md`, `docs/runbook.md`, `specs/073-manager-env-before-steps/`.

## Declared environment (feature 054)

Configuration page group showing what the container was built from. `target_image.py ensure
--declared-out` writes JSON v1 (`tag`, `apt`, `managers[]`, `setup_count`; no command text) to
`<state-root>/target-images/<segment>/declared.json`; `scripts/autonomous` `target_image_ensure` exports it as
`AUTONOMOUS_DECLARED_ENV` (`shell|console|release` only), `compose.target-image.yaml` passes it by name,
`config/runtime.exs` captures it into `:declared_environment` and deletes it from the OS env (no session
sees it, guarded by `session_env_inheritance_test`). `DeclaredEnvironment` (strict decoder, named reasons)
and `Web.DeclaredEnvironmentView` (pure; masks via `CredentialMask`) feed a read-only `ConfigLive` group
fixed at mount; absent or malformed data renders `unavailable` with a reason. Nothing under `lib/` reads
`.autonomous.toml`. No store change. See `docs/container.md`, `docs/runbook.md`,
`specs/054-declared-environment-in-console/`.

## Run defaults in the target file (feature 059)

`[run]` in `.autonomous.toml` declares per-target run defaults (`plan_stack`, `models.<phase>`, `analyze.*`,
`clarify.*`, `limits.*`); `AUTONOMOUS_PLAN_STACK` is retired (boot raises naming `run.plan_stack`).
`target_file.py` validates in `check` and prints JSON v1 via `run-defaults --repo`; the wrapper exports
`AUTONOMOUS_RUN_DEFAULTS` (only when `[run]` is non-empty), `config/runtime.exs` captures it into
`:run_defaults_raw` and deletes it from the OS env (no session inherits it). `RunDefaults` (`decode/1` strict,
`keys/0`, `app_env/1`, `boot!/0` before any child; `InvalidError`, `Report.format_reason({:run_defaults_invalid, …})`)
reuses the existing validators; `run_defaults_parity_test` keeps the Python and Elixir rules equal.
Precedence: run option > recorded checkpoint > file > default (`RunContext.merge_detailed/2`); resume models
follow live edit, then file; limits follow file. Store schema **v11**: `speckit_run_settings.sources`
(`SettingSource`, `Writer.record_resume_sources/2`/`replace_sources/2`, export `settings_sources`); Run Detail
shows `data-source`, Configuration labels the run-defaults group and a per-phase model chip (`live edit|file|default`,
`:models_live_edited`). `[run]` never enters the image plan hash. Constitution 12.0.1 (Principle V).
Smoke: `scripts/container-smoke.sh run-defaults`. See `docs/container.md`, `docs/runbook.md`, `specs/059-run-defaults-in-target-file/`.

## Private registries (feature 060)

`[[registry]]` in `.autonomous.toml` (`name`, `ecosystem`, `url`, optional `scope`; no `token` key, userinfo in
`url` refused) with the secret in the host env `AUTONOMOUS_REGISTRY_TOKEN_<NAME>` (`target_file.py registry_variable/1`).
`target_file.py registries --repo` (step 5, last call) exits **85** for an unset, empty or <8-char variable
(names only); `--write-overlay` writes the names-only Compose overlay (step 8a `registries_apply`, `dev|console|release`,
never `engine`). `target_image.py`: one `--secret id=<name>,env=<VAR>` per registry, a per-`RUN` token prelude on
manager/setup steps, single-pass output masking, then a layer scan of `docker save` — a hit removes the image and exits
**84** (`registry token check`). `[[registry]]` stays outside the plan hash (registry-only edit reuses the image); the
declared-environment JSON v1 gains `registries` (name/ecosystem/url, `DeclaredEnvironment.Registry`, Configuration
`registries` row). `RegistryTokens` (pure) feeds `CredentialMask` (also recurses tuples) and every `Store.Writer`
Mnesia write is masked; sessions inherit the variables untouched (`session_env_inheritance_test`). Constitution 13.0.0
(Principle III limits (5), (8)). No store change. Known limit: a token a session writes into a
worktree file is committed undetected. Tests: `registry_tokens_test`, `credential_mask_test`, `target_file_py_test`,
`target_image_py_test`, `container_target_file_cli_test`, `container_target_image_cli_test`, `declared_environment_test`,
`web/declared_environment_view_test`, `web/config_live_declared_env_test`. Smoke: `scripts/container-smoke.sh registries`.
See `docs/container.md`, `docs/runbook.md`, `docs/enforcement.md`, `specs/060-private-registries/`.

## Capabilities in the target image (feature 055)

`[image.capabilities]` in `.autonomous.toml` (`web = { playwright = "X.Y.Z" }`, `desktop`, `android`,
`docker`; booleans otherwise) builds the capability into the target image from the committed recipes in
`scripts/capabilities/` (registry `scripts/capabilities.py`, order web, desktop, android, docker; since 064 the recipes are the only
pin source, the Playwright version comes from the file, and `capability_recipes_test` guards `docker.sh`
equal to the `Dockerfile`'s engine-stage `ARG DOCKER_VERSION`). Only recipes in use enter the plan
hash and a fifth label `dev.autonomous.target.capabilities`, so no table or an all-`false` one keeps the 053
tag (SC-004) and the start line can say `building (changed: capabilities)`. Wrapper step 5a
`capabilities_apply`: `--viewer` needs `desktop = true` (exit 2), `docker = true` starts one engine sidecar
(`target_image.py engine` builds `autonomous-engine:local` when missing, 84 on failure), `android = true`
adds the `/dev/kvm` overlay (also with `--published`). `target_file.py check
--print-capabilities` prints the effective declaration; a manager or volume `env` entry naming a variable a
capability sets is refused. The declared-environment JSON v1 gains `capabilities` (decoded by
`DeclaredEnvironment.Capabilities`, absent = all off; `Web.DeclaredEnvironmentView` rows; one
Configuration `capabilities` row). `build|stop|port|viewer|remote|rpc|reset-cache|volumes|test` never read
the table. No store change. Constitution 11.0.0 (Principle III). Smoke:
`scripts/container-smoke.sh capabilities`. See `docs/container.md`, `docs/runbook.md`, `docs/enforcement.md`,
`specs/055-capabilities-in-target-image/`.

## Fixture target image in CI (feature 056)

`test/fixtures/ci_target/` (`.autonomous.toml` with `apt`, `setup`, `web`/`desktop`/`docker` capabilities, one
manager with `bin/fixture-tool`) is built in the `images` job on `autonomous-release:ci` via
`scripts/ci/image-runtime-check.sh build fixture <dir> <base>` (`target_image.py ensure`, segment
`ci-fixture-<run>-<attempt>`, `BUILDX_BUILDER=default`, no cache). The file is validated first
(`target_file.py check --print-capabilities`); new kind `fixture` (identity `AUTONOMOUS_CHECK_ANY_IDENTITY`,
default `1003:1004`) runs `start|entrypoint|browsers|display|viewer` plus `manager <tool>`, `package <pkg>`,
`docker`, then `stop fixture` (`if: always()`). Since 064 the fixture file is the only place the
Playwright version is declared; the `Dockerfile` has none (`ci_fixture_guard_test`). Never pushed; `publish`, `lib/`, `Dockerfile`, `docker-bake.hcl` untouched; no store
change. See `docs/container.md`, `docs/runbook.md`, `specs/056-fixture-target-image-in-ci/`.

## Harness contract v3 (feature 065)

Summary: the Claude-only Jido adapter and its SDK transport are replaced by `jido_harness` v3 over ACP
(`claude-agent-acp`); see "Harness boundary" above. Store schema unchanged. New: `Harness` (+ `Harness.Events`,
`Harness.Permission`), `SessionRequest`, conversation file format 3, cost kinds (`:tokens`), `FakeAcp` test
support, `test/integration/harness_contract_test.exs` (opt-in, real CLI). Removed: `SdkProxy`, `jido_claude` fork,
`implement_max_turns`, `FakeSdk` and every inline SDK fake, inline `--settings`. Constitution 18.0.0 (Principles I–IV, Technology Stack).
See `docs/harness-contract.md`, `docs/container.md`, `docs/enforcement.md`, `docs/runbook.md`,
`specs/065-harness-contract-v3/`.

## Harness routing per phase (feature 066)

One description file per harness, `priv/harnesses/<name>.json` (only `claude.json` ships; `test/support/harnesses/stub.json`
is test-only), read by `HarnessCatalog` (boot, `:persistent_term`, `HarnessDescription` strict decode) and by `scripts/target_file.py`
(parity-tested). Every Claude literal is a field read: provider, model names and defaults, integration dir, skill invocation,
prompt tool words (`PromptText`, `{{tool:…}}`/`{{invoke:…}}`), headless exclusions, credential names, wording-dependent checks.
`harness_name_guard_test` keeps harness names out of `lib/` and `scripts/*.py` except `HarnessCatalog.default_name/0`.
`[run.harness]` (`default` + routable keys; `init` refused) resolves per key through the pure `HarnessRoute`; precedence run option >
checkpoint > file > `claude` (`RunContext.harness_default|harness_routes`, sources `run.harness.<key>`); a `run.models.<key>` is
validated against the routed harness after routes are known (both validators). `TargetPreflight`/`Worktree` require the integration
dir of each routed harness; `HarnessReadiness` the CLI and credentials (refusal, or warning on a host). `init --harness/--model`,
exit 93. Store schema **v12**: `speckit_phase_attempt.harness` (`nil` reads as `claude`); Run Detail/Configuration show it, the run
report (`harnesses:` line) and PR body (`## Harnesses`, `HarnessNote`) only when a non-`claude` attempt exists, so a Claude-only run
is byte-identical to 065. Constitution 18.1.0. Smoke: `scripts/container-smoke.sh harness-routing`. See `docs/runbook.md`,
`docs/harness-contract.md`, `specs/066-harness-routing-per-phase/`.

## Fixed-environment misclassification (feature 067)

063's note made sessions report project packages and declared capabilities as missing. Now
`priv/prompts/fixed_environment.md` defines the environment as system packages, toolchains and declared
capabilities (project dependencies install from the committed manifest/lockfile into the worktree).
When the declared environment (054/055) has a capability on, `:implement`, `:converge` and remediation
prompts add `CapabilityNote.render/2` (`priv/prompts/capabilities.md` + bullets; `PhaseRequest`
`:capabilities`). `Autonomous.Capability` mirrors `scripts/capabilities.py` `REGISTRY`
(`capability_registry_parity_test`, `capabilities.py registry`) and holds the alias lists.
`NeedsHuman.Scan.classify/3` annotates listed names that alias a capability that is on; the reason
becomes `{:needs_human, {:missing_dependencies, names, [declared_capabilities: pairs]}}` (no match:
063's 2-tuple), built only by `NeedsHuman.missing_dependencies_reason/1`, never recomputed, escalation
behaviour unchanged. `Report`, Run Detail and Escalations (`Web.DeclaredCapabilityView`) render it. No
store change. Constitution 18.2.0. See `docs/runbook.md`, `specs/067-fixed-environment-misclassification/`.

## Session environment isolation (feature 068)

Sessions no longer inherit the orchestrator's runtime variables: `MIX_ENV`, `MIX_ARCHIVES`, `PHX_SERVER`, `ROOTDIR`, `BINDIR`, `EMU`, `PROGNAME` and every `RELEASE_*` variable.
`Autonomous.SessionEnv` (pure `names/0`, `prefixes/0`, `orchestrator_only?/1`, `overlay/2`; edge `declared/0`)
yields `SessionRequest.env` entries mapping each to `false` (unset under `env_mode: :overlay`), or to the
declared value when the target declares it (manager `env` via `DeclaredEnvironment`, `[[volume]]` `env` via
`AppliedVolumes`). Single site: `PhaseRequest.session_env/1` (test seams `:declared_env`, `:vm_env_names`).
`SessionRequest.env` accepts `String.t() | false`. `MIX_ENV` moved from `volumes.py` `RESERVED_VARIABLES` to
`ALLOWED_IMAGE_OVERRIDES` (declarable); `RELEASE_*` and `PHX_SERVER` stay reserved. Guard:
`session_env_isolation_test` (baseline from a raw request; `MIX_ARCHIVES` excluded from the received-env check
because the mise `python3` shim re-sets it for the fake agent). Out of scope: `AUTONOMOUS_*`, toolchain
defaults. Constitution 18.3.0 (Principle III). No store change (schema stays v12). See `docs/container.md`,
`specs/068-session-env-isolation/`.

## Drain on every retry (feature 069)

Issue #90: a supersession drain was honoured only after a clean session, so retries kept
spawning sessions. Now `Chunking.next/2` (`drain?` signal) replaces every same-scope re-dispatch
after a session with `{:halted, :superseded, state}` (real failures still win; no counter is
consumed). `PhaseStep` returns `{:halted, :superseded}` for a due retry under a drain,
`AnalyzeRunner` ends a halted analyze with no gate or remediation, and `FeatureRunner` skips the
pre-phase remediation transient retry and ends before the target phase (no checkpoint written, so
resume restarts at the target phase). No store change. See `docs/runbook.md`,
`specs/069-drain-on-retry/`.

## Bugfix workflow (feature 070)

`run_spec(desc, workflow: :bugfix)` (also with `issue:`; console "Kind of work") drives the Spec Kit `bug` extension
as `assess → review → fix → test`. `Feature.workflow` (`:sdd` default) selects the path; an sdd feature is unchanged.
Pure: `Bugfix.next/3` (table in `specs/070-bugfix-workflow/contracts/bugfix-transitions.md`; row 0 is
`Pipeline.session_gate/3`), `BugReport` (only module that knows the report wording), `BugDir` (`.specify/bugs/<id>-<slug>[-n]/`),
`BugfixOutcome`, `BugfixNote` (PR `## Bug fix` section). Done needs `verified` with reproduction, new tests and regression
all `pass`. A reject, a fix asking to reassess or an unconfirmed test starts the next attempt
(`run.bugfix.max_attempts` / `bugfix_max_attempts`, 1–5, default 2); failed source is reverted by
`Worktree.revert_attempt/4`, reports kept; at the limit `{:escalated, {:bugfix_exhausted, n, cause}}`. Assess and review
may change nothing outside `.specify/bugs/`; `RunFeaturePhase` clears this and later reports before each session.
Preflight needs the `speckit-bug-{assess,fix,test}` skills (`specify extension add bug`; never installed by the
orchestrator). `review` is our prompt (`priv/prompts/bug_review.md`). Phases `assess|review|fix|test` are routable
in `run.models` and `run.harness`. Recovery, resume and drain are per phase and attempt. Report directories count as
taken spec numbers. Store schema **v13**: `speckit_feature_run.workflow`, `speckit_phase_attempt.bugfix_attempt`,
`speckit_checkpoint.bugfix_attempt`. Constitution 18.4.0. Opt-in real run:
`test/integration/bugfix_contract_test.exs`. See `docs/runbook.md`, `docs/workflow.md`, `specs/070-bugfix-workflow/`.

## Session deadline awareness (feature 071)

A session cut at its wall clock used to leave `{phase, :error}` and no trace of what it was running (the
r000020 post-mortem). Three changes, all additive. **Store schema stays v13; no constitution change** (18.4.0).

- **Input recording.** `Harness.Events` emits a new normalized event `:tool_input` (`call_id`, merged non-empty
  `input`) when a `tool_call_update` changes a call's input, before the terminal `:tool_result`; `PhaseResult.reduce/1`
  ignores it. Conversation file stays format 3: a new `tool_input` entry kind (signal only, no row; `strip_binary/1`
  then `CredentialMask`) and an optional `end.running` list (`call_id`, `name`, `input`, `started_at`, by `started_at`) for calls
  with no result at the end. `ConversationRecorder` tracks `open_calls`. Pre-071 files render byte-identically.
- **Deadline reason.** `RunningCalls` (pure) folds the `:tool_call|:tool_input|:tool_result` events `PhaseSession`
  forwards from the fold Task (drained on every exit) into `last/2`; a cut puts `PhaseResult.deadline`
  (`%{deadline_ms, running}`, via `deadline_exceeded/3`). `PhaseResult.put_deadline/2` lifts it into the `:deadline` gate
  signal. `Pipeline.session_gate/3` order: missing dependencies, branch drift, session death, **deadline**, backgrounded,
  outstanding work, other error, missing artifact; `Bugfix.next/3` row 0 inherits it. `Chunking.next/2` row 4 yields
  `{:deadline_exceeded, ref, d + no_progress}` instead of `:stuck_task_phase` when the signal is set; remediation yields
  `{:deadline_exceeded, {:remediation, n}, d}` (session death still wins). `DeadlineOutcome.describe/1` is the one
  renderer (`Report`, Run Detail, Mission Control, Runs, Escalations, `Chunking.failure_sentence/1`);
  `ConversationRows.outcome/1` derives the status-line sentence from the `end` entry. Status, retry and escalation
  unchanged; the deadline still lives only in `PhaseSession.reduce/2`.
- **Deadline-aware prompts.** `PhaseRequest` appends `priv/prompts/session_budget.md` (end time UTC floored to the minute,
  whole minutes; `:now` pins it in tests) last in every builder including init and remediation. `headless_rule.md` drops
  "explicit long timeout" for a one-third rule; the background retry note follows. Bugfix `assess|fix|test` get
  `report_draft.md` (draft report early); **`analyze` is the exception** (read-only, reports in its final message, R9).
  Shell caps (`ShellTimeouts`) untouched.
- **Q6/Q7 (`docs/harness-contract.md`).** Q6 **workable with a limit**: the command is on the permission request's
  `rawInput` before it runs, but read-only shell commands raise no request. Q7 **no**: `Session.steer/3` returns
  `{:ok, turn_id}` yet the model never acts on the message. No runtime change (FR-018); remaining-time caps or a
  wrap-up message are a later feature. Probes: `test/integration/harness_contract_test.exs`.

Guards: `conversation_golden_071_test`, `deadline_outcome_test`, `running_calls_test`, `feature_runner_deadline_test`,
`prompts_test`. See `docs/runbook.md`, `docs/harness-contract.md`, `specs/071-session-deadline-awareness/`.

## Bugfix attempt routing (feature 072)

070's bugfix workflow reassessed (reverted source, restarted at `assess`) on any `test` result that was not
a confirmed `verified`; the r000020/r000021 post-mortems showed two cheap cases that should not. All
additive: **`max_refixes = 0` and `accept_deferred = false` reproduce 070/071 byte-for-byte** (transitions,
prompts, records, surfaces; guarded by the parity sweep in `bugfix_test`, `prompts_test`). Store schema **v14**:
`speckit_feature_run.bugfix_outcomes` (`[%{attempt, refix, route, cause, at}]`, `nil` reads `[]`) and
`.verify_after_merge` (`%{attempt, checks, at}`), `speckit_checkpoint.bugfix_refix` (`nil` reads 0); written in
the same transaction as the attempt row and checkpoint (`record_phase_attempt/2` `:bugfix_outcome`,
`:verify_after_merge`; outcomes dedupe on `{attempt, refix}`). **Constitution 19.0.0** (Principle V, Development
Workflow gate bullet).

- **Cause visible everywhere.** Every ended attempt's cause is recorded and rendered by one function,
  `BugfixOutcome.cause_text/1` (+ `verify_after_merge_text/1`): Mission Control/drawer sublabel
  (`attempt 2/3 · attempt 1 ended: …`), Run Detail (`data-bugfix-outcomes`, `data-verify-after-merge`), the
  `bugfix:` report line, one info log line per transition, PR `Earlier attempts:`. `ConsoleHydration`/
  `ConsoleReadModel` rebuild it from the store. No surface composes its own wording.
- **Re-fix (row 10a).** `Bugfix.next/3` returns `{:refix, {:test_only, checks}}` when reproduction and
  regression pass, `Reassess: no`, and every other non-passing check names a `[fix-test: <path>]` that
  `BugfixRoute.owned/2` (edge: `BugfixRoute.Scan`, fork-point diff minus the report dirs) confirms is in this
  attempt's changes, while `refix_left > 0`. `FeatureRunner` then archives `fix.md`/`test.md` as
  `fix.refix-<k>.md`/`test.refix-<k>.md` (`BugDir.archive_names/3`), reverts nothing, records the outcome
  (`route: :refix`) and checkpoint `{:fix, attempt, bugfix_refix: k}` in one transaction, and re-runs `fix` in the
  **same attempt**. Row 11 gains cause notes (`not_owned`, `refix_spent`, `refused`); the 3-tuple cause is
  unchanged when none applies. The pure rule lives in `BugfixRoute.test_only?/2`.
- **Verify after merge (row 10b, opt-in).** `accept_deferred`: reproduction and regression pass and every other
  non-passing check carries an accepted `[deferred: <category> [<subject>]: <reason>]` ⇒
  `{:done, {:verify_after_merge, accepted}}`, status `:done` with a decoration (`{:done, :verify_after_merge}`),
  PR `### Verify after merge` checklist. `DeferralGuard.accept/3` (pure; edge `DeferralGuard.Scan` reads tracked
  manifest/lockfiles) refuses what the container already provides: `docker = true` refuses every `environment`
  deferral, any declared capability that is on (`Capability.match/2`, 067 — no second list), a project dependency,
  an unknown category, a malformed marker; reproduction/regression are never deferrable.
- **Reader and prompts.** `BugReport.parse_test/1` (still the only module that knows report wording) adds
  `reassess`, per-check `fix_tests`/`deferral`; unknown or malformed wording is absent, never inferred.
  `priv/prompts/bug_test_markers.md`, `bug_test_deferred.md`, `bug_fix_tests.md`, `bug_refix.md` are appended by
  `PhaseRequest` before `session_budget.md`, only when the matching setting is on.
- **Settings.** `run.bugfix.max_refixes` (0–3, default 1; run option `bugfix_max_refixes:`) and
  `run.bugfix.accept_deferred` (default `false`; `bugfix_accept_deferred:`), validated by `target_file.py` and
  `RunDefaults` (`run_defaults_parity_test`), same precedence/sources as `bugfix_max_attempts`, refused at start as
  `{:preflight, [{:invalid_bugfix_max_refixes, v} | {:invalid_bugfix_accept_deferred, v}]}`; Trigger "Kind of work:
  bug fix" exposes both.
- **Guidance scope (FR-022).** `resume`/`continue_run` `:prompt` reaches only the resumed phase's sessions in the
  resumed attempt (plus that attempt's re-fix `fix` when resumed at `test`); never a later attempt
  (`RunFeaturePhase.resume_prompt_for/3`, `resume_attempt` agent state).

Guards: `bugfix_route_test`, `deferral_guard_test`, `bugfix_test` (parity sweep, re-fix bound property),
`feature_runner_bugfix_{outcomes,refix,deferred}_test`, `store/migration_v14_test`, `run_defaults_parity_test`,
`design_contract_test`. Opt-in real probe: `test/integration/bugfix_contract_test.exs`. See `docs/runbook.md`,
`docs/workflow.md`, `specs/072-bugfix-attempt-routing/`.

## Test fixtures

`test/fixtures/breakdown/` is the **LedgerLite** 7-feature backlog, the golden
input for the `Backlog` parser and the LedgerLite dry-run tests. `breakdown_duplicate/` proves the one remaining load-time
guard fires: two files whose `NNN` prefixes are numerically equal raise
`Backlog.DuplicateNumberError`. `docs/breakdown-format.md` is the parser's
format contract.

## Single-spec from a GitHub issue (feature 051)

`run_spec(desc, issue: 42 | "#42" | url)` and the console single-spec `issue` field start an ad-hoc
run from an issue of the target repo. Pure: `IssueRef` (parse, `parse_remote`, `same_repo?`), `Issue`
(`classify/2`, seed, `pr_note/2`, `pr_text/2`, `Issue.Link`), `IssueGuard.blocking/2` (duplicate rule).
`IssueReader` is the only `gh` GraphQL contract (one read-only call: issue + default branch,
orchestrator-side with `publish_env`; never in a session, guarded by `issue_session_isolation_test`);
facade steps: parse → remote match → PR credential → read → duplicate check → worktree. Every refusal
is `{:error, {:issue, reason}}` rendered by `Report.format_reason/1`, with nothing created. Title drives
`SingleSpec.slug/1`; `priv/prompts/issue*.md` add a third-party-data block to every session. Persistent
link = `Feature.issue` (store schema **v10**, `nil` = none) flowing through `Recovery.to_feature/1`;
PR body ends `Closes #N` only when base = recorded default branch, else `Refs #N`. `:issue` is refused
on `run/1`/`resume/2`/`continue_run/1`/`resume_run/1`. Console: `Web.IssueForm`, `Web.IssueView`
(Run Detail row). Opt-in real read: `issue_read_integration_test` (`AUTONOMOUS_ISSUE_IT_REPO|NUMBER`).
Fresh feature branches fork from `<pr_remote>/<base>`: `Worktree.refresh_base/2` (bounded `timeout git fetch`,
`Config.refresh_base?/0`, off in tests) runs before spec-number allocation in `seed_executor`/`run_fresh`.
See `docs/runbook.md`, `specs/051-issue-single-spec/`.

## Multi-modal single-spec (feature 047)

`run_spec/2` and the console single-spec form accept attachments at start only. `Attachment`
(pure struct/manifest entry: `stored_name` limited to `[A-Za-z0-9._-]`, `original_name`, type,
size, `sha256`), `Attachments` (`load/2` → `{manifest, payloads}` held in the seed-executor
closure, `commit/3`, `verify/2`, `prompt_block/2`, `pr_note/1`), `Attachments.Sniff` (content
signatures before extension) and `Attachments.Limits` (`AUTONOMOUS_ATTACHMENT_MAX_FILES|FILE_BYTES|TOTAL_BYTES`,
10 / 6 MB / 25 MB; the per-file default is the largest whose `Read` fits the transport's 16 MiB line ceiling, `Config.session_max_line_bytes/0` clamps to it). Files are committed by `Worktree.commit_paths/3` into
`specs/<id>-<slug>/attachments/` before the seed; sessions open them with `Read` (adapter does
not forward `RunRequest.attachments`). `FeatureRunner.run/2` entry verifies sha256 →
`{:attachments_changed, names}`; no new `Pipeline` gate. Store schema v9. Prompt block via
`PhaseRequest` (`priv/prompts/attachments*.md`); unreadable attachment is material at clarify.
**Deliberate exceptions to FR-022 (text-only unchanged):** R3 — the ACP frame limit is 16 MiB for every session
(`config :jido_harness, :acp_max_frame_bytes`, `Config.session_max_line_bytes/0`); R8 — `ConversationEntry`
replaces base64 source blocks with a text placeholder in every session. Console: `Web.AttachmentForm`
(pure upload triage), `Web.AttachmentsView` (Run Detail list), `TriggerLive` upload via LiveView
`allow_upload`. See `docs/runbook.md`, `specs/047-multimodal-single-spec/`.
