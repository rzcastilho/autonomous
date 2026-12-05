# Research: Init generates the target file

Every decision below resolves a question the spec left to the plan (spec Assumptions: names, exit
codes, where the session and the checks run, how SC-001/SC-005 are tested). Nothing is left as
NEEDS CLARIFICATION.

## R1. Where `init` runs: the session in a container, the checks on the host

**Decision**: `scripts/autonomous init` drives the command from the host. The agent session (and the
preflight that creates the worktree) runs in a one-shot container on the base image (`docker compose
run --rm`, new entrypoint command `init-session`). Checks 1-3 and the commit run on the host, in the
wrapper, through a new stdlib helper `scripts/target_init.py` plus the existing `target_file.py` and
`target_image.py`. The retry is a second `init-session` container run.

**Rationale**: Check 3 must build the target image "with the same build as a start" (FR-011), and a start
builds it on the host (`target_image.py ensure`, feature 053); the agent container never has the host
engine socket (Principle III), and the rootless sidecar exists only for targets that already declare
`docker = true`. Check 2 must be "the same validation as a start" (FR-010), which is
`target_file.py check` run by the wrapper on the host; the release image does not even ship `scripts/`.
So checks 2 and 3 can only be literally the start's own code if they run where a start runs them. The
session, on the other hand, must be "like every other session" (FR-017: recorder, masking, deadlines,
shell timeouts): that is the Elixir session stack, which only runs in the container. Two short container
runs at most (attempt 1, retry) is the cost.

**Alternatives considered**:
- Whole loop in Elixir in one container run: cannot build the target image (no engine) and cannot run
  `target_file.py` in a release image. Rejected.
- Whole loop on the host in Python, starting the `claude` CLI directly: a second session stack with no
  recorder, masking, deadline or SessionExit handling. Violates FR-017 and Principle III ("sessions run
  in the container"). Rejected.

## R2. The init VM: no application start, no store

**Decision**: `init-session` does not start the `:autonomous` application. The dev shape runs
`mix autonomous.init` (`@requirements ["app.config"]`, like `autonomous.instance`); the release shape runs
`bin/autonomous eval 'Autonomous.Init.Cli.main()'`. Both call `Autonomous.Init.Cli.main/0`, which calls
`ContainerGuard.check!/0`, starts the session dependencies (`Application.ensure_all_started(:jido_claude)`,
which pulls `jido_harness`), and starts `Autonomous.Init.Runtime`, a small supervisor holding exactly what
a recorded session needs: `Phoenix.PubSub` (`Autonomous.PubSub`), `Autonomous.ConversationRegistry`,
`Autonomous.ConversationSup`, `Autonomous.SessionSup`. Arguments arrive as environment variables
(`AUTONOMOUS_INIT_STATE`, `AUTONOMOUS_INIT_ATTEMPT`), because `bin/autonomous eval` passes no argv; the exit
status is `System.halt/1`.

**Rationale**: FR-016/SC-007 ("0 run records") then hold by construction: the store is never opened, so no
record can be written, and a second VM never contends for the instance's Mnesia directory. Skipping
`Application.start/2` also skips `Instance.verify!/0` (which expects the instance lock) and the console
endpoint. `Conversation.close/3` already rescues a missing `Autonomous.Workers` table (drain predicate
`false`), so the worker registry is not needed.

**Alternatives considered**: a boot flag inside `Autonomous.Application.start/2` that skips the store and
the endpoint — changes the boot path of every command (FR-020 risk) for one caller. Rejected.

**To verify during implement**: that `jido_claude` starts with only `app.config` loaded (the
`autonomous.instance` task proves config loading; the integration tag covers the real CLI).

## R3. Base image and compose project

**Decision**: the base image is chosen by the existing `identity_image` order used by `stop`/`port`: the
local dev image, else the local release image, else the reference a `release --published` start recorded;
none is exit 5 (unchanged text). The container runs under the instance's own project
`autonomous-<segment>` (the dev shape reuses its `_build`/`deps` volumes), service `dev` or `release`, with
`run --rm --no-deps -T` and no published port. `--published` stays release-only (79, unchanged).

**Rationale**: no new image rule; and a later `console`/`shell` start on the same base computes the same
target-image tag, so US1 scenario 3 ("a start reuses the image `init` proved") holds when the start uses the
base `init` used. The one-off container carries the project label, so `live_check` refuses a concurrent
`console`/`release` start for the same target with 75 while `init` is in its session.

## R4. Concurrency: one host lock for the whole command

**Decision**: right after the segment is known, the wrapper takes `flock -n` on
`<state_root>/init/<segment>/init.lock` (file descriptor 8) and holds it until the command ends. Busy ⇒
exit 87 naming the dedicated branch and worktree. `flock` (util-linux) missing ⇒ exit 2 naming it.

**Rationale**: the instance lock is held by a container only while it runs; between the session and the
retry the host builds the image for minutes. A host lock covers the whole command, including the checks and
the commit, so a second `init` can never interleave. Linux is already the only supported host.

**Alternatives considered**: the entrypoint instance lock (released between container runs); a lock taken
in Python (would have to wrap the sh loop). Rejected.

## R5. Fixed names

**Decision**: branch `autonomous-init`; worktree `<state_root>/worktrees/<segment>/init` (the instance's
worktree root, `Layout.worktree_root/2`); per-invocation state directory
`<state_root>/init/<segment>/<YYYYMMDDTHHMMSSZ>/` (owner-only); conversations under
`<state_root>/transcripts/<segment>/init/conversations/init/<stamp>/`.

**Rationale**: feature worktrees are `<spec_id>-<slug>`, so `init` never collides with one; a flat branch
name avoids a ref-namespace clash with a `feature` or `autonomous` branch. The worktree root is already
trusted by the entrypoint (`trust_workspaces`, feature 036), so the session meets no trust dialog. Deriving
both names from the segment makes a leftover findable (FR-004).

## R6. Strict base fetch

**Decision**: new `Worktree.fetch_base/2` → `{:ok, "<remote>/<base>", sha} | {:error, {:fetch_failed,
remote, output}} | {:error, {:base_missing, remote_ref}}`, using the same `bounded_fetch/3`
(`timeout -k 2 <secs> git fetch`, `PublishAuth` mode and env, `Config.refresh_base_timeout_ms/0`),
`Config.pr_base/0` and `Config.pr_remote/0`. `refresh_base/2` keeps its lenient contract byte-identical.
The remote check is `git cat-file -e <remote>/<base>:.autonomous.toml` (git state only, FR-003); a symlink
or directory entry at that path counts as present.

**Rationale**: `refresh_base/2` deliberately never fails a run; `init` must refuse on a failed fetch
(clarification Q3). Sharing `bounded_fetch/3` keeps "the same bounded fetch".

## R7. Where each refusal happens (all before any session)

| Order | Refusal | Where | Exit |
|------:|---------|-------|-----:|
| 1 | usage, unknown/forbidden option | wrapper | 2 |
| 2 | not Compose v2 | wrapper | 3 |
| 3 | target not a git repository | wrapper (`resolve_target`) | 4 |
| 4 | `.autonomous.toml` in the checkout | wrapper, no docker call | 86 |
| 5 | `python3` < 3.11 or `flock` missing | wrapper | 2 |
| 6 | no base image | wrapper (`identity_image`) | 5 |
| 7 | another `init` holds the target | wrapper (host lock) | 87 |
| 8 | fetch failed / remote base ref missing | container, `Init.Prepare` | 88 |
| 9 | `.autonomous.toml` on `<remote>/<base>` | container, `Init.Prepare` | 86 |
| 10 | branch `autonomous-init` or the worktree path exists | container, `Init.Prepare` | 87 |

Refusals 1-10 create no branch, worktree, image or record; 8-10 run before `git worktree add`. The order
puts the cheap, offline checks first; FR-003's "fetch, then check" order holds for the remote check, which
is the only one that needs the fetch.

## R8. Exit codes

**Decision**: 86 file already exists (checkout or remote base); 87 init state exists or another `init`
holds the target; 88 base branch could not be fetched or is missing on the remote; 89 `init` ended without
a proven file (second failed check, failed session, commit failure) — worktree kept. Interrupt: the shell's
130/143 propagate; nothing is committed.

**Rationale**: each code has a different fix (delete/merge state, clean up a leftover, fix the network or
`AUTONOMOUS_PR_BASE`, read the failure). Codes 2-5 keep their meaning.

## R9. Check 1 (only the file changed)

**Decision**: `target_init.py scope --state <dir>` on the host. Stray =
(a) every entry of `git status --porcelain=v1 -z --untracked-files=all` whose path (either side of a rename
or copy) is not `.autonomous.toml`, staged or not; (b) one entry per commit in `<fork>..HEAD`
(`commit <sha> <subject>`); (c) `HEAD` not on `refs/heads/autonomous-init` (`branch <name|detached>`).
`.autonomous.toml` missing at the root is not a check 1 failure: check 2 reports it ("file not found", spec
edge case). Ignored paths are not stray.

**Rationale**: FR-009 lists exactly these classes. Ignored paths cannot reach a commit and a session that
probes the toolchain may create them (caches, build output); counting them would fail almost every honest
run. A session commit or a branch switch is reported, never undone by the orchestrator (the retry prompt
tells the agent how to restore the branch).

## R10. Check 2 and check 3 = the start's own steps

**Decision**: check 2 = `target_file.py check --repo <worktree> --print-capabilities` (stderr captured
verbatim, including the closing line). Check 3 = `target_file.py registries --repo <worktree>` (85 text on
failure) followed by `target_image.py ensure --repo <worktree> --segment <segment> --base <base image>
--state-root <state_root>` (84 text on failure: step, 40-line masked tail, log path), then, when check 2's
`--print-capabilities` line shows `docker = true`, `target_image.py engine` (84 on failure), as the start's
step 5a does. A failing check's output goes to the terminal and to `attempt-<n>.check<k>.txt`. On a pass,
check 2's output (the capabilities line on stdout, the expected "differs from its committed version"
warning on stderr) is not shown; check 3's stderr (build progress) is always shown.

**Rationale**: FR-010/FR-011 ask for the start's validation and build, not copies. The worktree path stands
in for `--repo`; the validator reads only `.autonomous.toml` and the manager `files` it names (Principle III
limit (4)). Constitution amendment (R13) covers reading the file from the init worktree.

## R11. Retry

**Decision**: one retry per command (FR-012). The host writes `attempt-1.feedback.txt` (check number and
name, then the captured text verbatim). The retry session runs in the same worktree with prompt =
`priv/prompts/init_retry.md` + fork sha + the feedback in a fenced block; it gets no replay of attempt 1
(spec Assumption). After the retry, checks run again from check 1. A second failure ⇒ 89, worktree kept.
A session that fails (deadline, error, death after `SessionRetry.once/2`) ends `init` with 89 without
running the checks and without spending the retry.

**Rationale**: the retry exists to fix the agent's file; a session that never finished produced nothing to
judge. Session death keeps its existing single restart (spec edge case), recorded as its own conversation.

## R12. Model route `:init`

**Decision**: `Config.model_for(:init)` returns `models()[:init]` when the operator configured one
(`config :autonomous, models: %{…, init: "sonnet"}`), else `"opus"` (`@default_init_model`). Neither
`@default_models` nor `config :autonomous, models:` gains an `init` entry, because `Config.models()` feeds
`RunDefaults.app_env/2`, `LiveConfig` and every run's recorded settings; adding `init` there would change
what every run records and what the Configuration page lists (FR-020). Same pattern for cost:
`Config.cost_estimate(:init)` returns the configured `cost_estimates[:init]`, else `0.60`
(`@default_init_cost_estimate`, an Opus-phase figure like `plan`), with no entry in the shared map.
`RunDefaults` `@phases`, `target_file.py` `RUN_PHASES` and `Pipeline.phases/0` stay unchanged, so
`run.models.init` is refused by the file validator and by `RunDefaults.decode/1` (parity test pins it).

## R13. Constitution 14.0.0

Principle III limits (1)-(3) and the Persistence conversation-file clause name feature worktrees and run
records; `init` needs four precise changes:
1. limit (1): besides the operator's checkout, `init` reads the proposed `.autonomous.toml` (and the manager
   files it names) from its own dedicated worktree, only to validate and build it;
2. limit (2): `init` is the one command that runs a session for a target without the file;
3. limit (3): `init` proposes the file on a dedicated branch; publishing it as a pull request is a later
   slice; the orchestrator itself writes nothing but that one commit;
4. limit (8): `init`'s proof build hands declared registry tokens to build steps an agent wrote and no human
   has reviewed yet; this is accepted (the build is the start's own, the steps run only in an image build,
   the layer scan still applies) and `init` prints one line per token variable it hands over;
5. Persistence: an `init` session's conversation file has no Mnesia record; its path, printed by `init`, is
   the receipt; it lives under the transcript root, owner-only, like every other.
MAJOR because a limit is relaxed (repo precedent: every Principle III limit change was MAJOR). The
amendment lands before implementation (T001 is the first task), so no implement or analyze pass reads a
13.0.0 constitution against this design. Principle IV needs no change: `init` uses the estimate fallback
(R12).

## R16. Host-side git against a session-touched repository

**Decision**: the target's `.git` is writable from the session container (the repository is mounted
read-write; `git worktree add` runs there). Two layers keep the host from running session-planted code:

1. `target_init.py snapshot --state <dir>` runs on the host before each attempt's container and records a
   sha256 per git control file: `<common>/config`, every file under `<common>/hooks/`,
   `<common>/info/attributes`, and `<common>/worktrees/init/config.worktree` (absent before attempt 1, since
   `prepare` never writes it), each `absent` when missing, into `attempt-<n>.gitdir.json`. Paths come from `git rev-parse --git-common-dir`, run before the
   session. `scope` compares first, by reading those files directly (no git invocation), and reports each
   change as `gitdir <path>`; when any line exists it stops without running git.
2. Every host-side git invocation of `init` (the wrapper's checks 1-3 and the commit, including
   `target_file.py`'s `drift`) runs with `GIT_CONFIG_COUNT=2`, `core.fsmonitor=false`,
   `core.hooksPath=/dev/null` in the environment, and the commit adds `--no-verify`.

**Rationale**: forced config alone cannot enumerate every config-driven command (filter drivers, external
diff); the snapshot refuses any control-file change before git reads the worktree, and the forced config
covers the attempt-1 window where the worktree's own gitdir did not exist yet. The start path's own
`drift` exposure predates this feature and is left to a separate change.

## R14. Agent contract: prompt + embedded schema

**Decision**: `priv/prompts/init.md` (instructions of FR-006, the closing rationale format) and
`priv/prompts/init_schema.md` (every key the validator accepts, with types and one example). The request
prompt for attempt 1 is exactly `init.md` + `init_schema.md` + the headless rule; nothing derived from the
target. A parity test fails when `target_file.py` gains a key the schema does not name.

**Rationale**: the release image ships no orchestrator docs and the worktree holds none, so the schema has
to travel in the prompt (FR-007: "prompt and schema are the agent's whole contract").

## R15. Testing SC-001 and SC-005

**Decision**: hermetic tests cover every deterministic part (prepare refusals with temp bare remotes; request
builder; check 1 classes; CLI ordering and retry flow with `StubDocker` and a stubbed `init-session`
container that writes a scripted file per attempt). SC-005's mechanism (the violation text reaches the
retry prompt; a valid second attempt is committed) is proven hermetically: the stubbed attempt 1 writes an
unknown key, the test asserts the retry's feedback file holds the validator's text, and the stubbed
attempt 2 writes a valid file. SC-001 (a real agent reads `mise.toml` and the CI workflow) is proven by the
hand-run smoke `scripts/container-smoke.sh init` against a committed fixture
(`test/fixtures/init_target/`: `mise.toml`, `.github/workflows/ci.yml` installing `libpq-dev`), like every
other smoke of this repository.

**Rationale**: the default suite stays hermetic (Quality & Test Discipline); real sessions cost money and
are non-deterministic, so the real-agent proof is a recorded smoke run, not a CI test.
