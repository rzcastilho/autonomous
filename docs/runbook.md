# Operator runbook

How to run the orchestrator, watch a run, unblock it, and verify what it
produced. The operator surface is `iex` inside the container
(`Autonomous.{run, run_spec, status, print_status, resolve, resume,
continue_run, end_run}`) plus the LiveView console served by the same
instance. New here? Start with `QUICKSTART.md`.

Everything here was first validated against the LedgerLite greenfield target.

---

## Run in the container (031) — the primary path

The orchestrator starts **only inside its container**. A host `iex -S mix` or
`mix phx.server` is refused at boot, before the store opens, with the message
`autonomous refuses to start outside its container`. `mix compile` and
`mix test` still run on the host. The check prevents accidental host starts; it
is not a security boundary.

Requires Docker Engine + Compose v2 on Linux (other engines are unsupported).

```bash
cp .env.example .env            # fill in credentials (git-ignored)
scripts/autonomous build        # once, and after Dockerfile / mise.toml changes
scripts/autonomous shell --target /path/to/target-repo
```

`shell` opens `iex` inside the container with the operator API
(`Autonomous.run/1`, `status/0`, …) and prints the target, the instance node,
and the console address. Use `Autonomous.*` exactly as in the sections below.

**The container is the boundary (039).** Every orchestrator session runs with
full tool access (every permission request approved but `Agent`/`Task`/`ScheduleWakeup`/`Monitor`) and no in-tree deny list — there is no
containment profile and no scope-guard hook. If a run is started where the boot
guard was deliberately disabled (host development, test), `run/1`,
`run_spec/2`, `resume/2` and `continue_run/1` log a multi-line warning that the
run is starting **outside** the container, naming `scripts/autonomous` as the
supported runtime — and the run proceeds. The console's Trigger start-confirm
shows the same warning line.

- **One target per instance.** The container serves the repository named by
  `--target`; a facade call naming another repository raises
  `Autonomous.Instance.NotServedError`. Start a second instance with another
  `--target` to work on two repositories at once. A second instance for a target
  already served exits `75` naming the live instance.
- **Same-path mounts.** The target and `~/.autonomous` are mounted at the same
  absolute path inside and outside the container, so `git worktree` paths resolve
  from both sides. `git -C <target> worktree list` works from the host.
- **Credentials** come from `.env` at run time, never from the image:
  `ANTHROPIC_API_KEY` or `CLAUDE_CODE_OAUTH_TOKEN` for the agent, host SSH agent (push) and
  host `gh` login (PRs) forwarded by the wrapper, optional `GH_TOKEN` fallback, required `GIT_AUTHOR_*` / `GIT_COMMITTER_*` (name and email; never
  blank) for the commit identity, and `ANTHROPIC_DEFAULT_OPUS_MODEL` /
  `ANTHROPIC_DEFAULT_SONNET_MODEL` to pin the model aliases (the entrypoint warns
  when they are unset). `--with-login` mounts the host `~/.claude` and
  `~/.claude.json` instead (opt-in; a token in `.env` still wins).
- **Console.** Published on `127.0.0.1` only. The wrapper prints the address; use
  `--port <n>` to choose it (exit `76` when busy). To run the console without an
  operator shell: `scripts/autonomous console --target <repo>` (detached; waits until
  the console answers, then prints the address) and `scripts/autonomous port --target
  <repo>` to print it again. The console is not reachable from another machine; to
  watch it remotely, tunnel it (`ssh -L`).
- **Ending a session.** Leave `iex` with `System.stop()`, not Ctrl+C-Ctrl+C or
  `System.halt/1`: a hard halt right after a write lost the last record of the Mnesia
  log in the smoke checks (a release `docker compose restart` kept history).
- **State.** Each target gets its own store under
  `~/.autonomous/instances/<segment>/`. The pre-031 `~/.autonomous/mnesia` is
  neither read nor deleted; worktrees and exports stay where they were.
- **Spend is per instance.** Each instance reports its own spend; total spend
  is the sum across running instances.
- `scripts/autonomous stop --target <repo>` removes the containers (state root
  untouched); `--purge` also removes that target's build volumes, its declared
  volumes (041), its engine storage volume (046) and its target images (053).
- `console` and `release` wait up to `AUTONOMOUS_START_TIMEOUT` seconds (default 900,
  which covers a first target-image build) for the console to answer.
- `scripts/autonomous test [args]` runs `mix test` inside the image.

### Release image (self-contained)

For a long-lived instance with no toolchain at runtime:

```bash
openssl rand -base64 48                  # put the output in .env as AUTONOMOUS_SECRET_KEY_BASE
scripts/autonomous build --release       # autonomous-release:local (and the dev image)
scripts/autonomous release --target /path/to/target-repo   # detached; prints the console address
scripts/autonomous remote  --target /path/to/target-repo   # remote iex into the running release (terminal only)
scripts/autonomous rpc     --target /path/to/target-repo 'Autonomous.print_status()'   # one expression, for scripts
scripts/autonomous stop    --target /path/to/target-repo
```

Never pipe into `remote`: when its input ends, the remote shell halts the release node
(and any run in flight). The wrapper refuses `remote` without a terminal (exit 2); use
`rpc` from scripts.

The release refuses to start without `AUTONOMOUS_SECRET_KEY_BASE` (at least 64 bytes),
naming the variable. History is kept under `~/.autonomous/instances/<segment>/`, so
`docker compose -p autonomous-<segment> restart release` keeps it. Details:
[container.md](container.md).

On the host, the orchestrator itself runs only `mise exec -- mix compile` and
`mise exec -- mix test`; the wrapper needs `python3` >= 3.11 and `flock`.

---

## Prerequisites

The image provides the toolchain and the Claude Code CLI; the host needs only
Docker + Compose v2, `python3` >= 3.11, `flock`, and a filled `.env` (see
"Run in the container" above). Two things still matter on the host:

1. **Model pins (required for reproducibility).** Per-phase routing uses CLI
   **aliases** (`opus`/`sonnet`); the pinned catalog rejects full model
   strings. Pin the alias → full-model mapping in `.env`, or every run silently
   floats to the CLI's current defaults:
   ```dotenv
   ANTHROPIC_DEFAULT_OPUS_MODEL=claude-opus-4-8
   ANTHROPIC_DEFAULT_SONNET_MODEL=claude-sonnet-5
   ```
2. **Host development (compile/test only).** Elixir 1.20.2 / OTP 28.5.0.6 via
   mise — run every command through `mise exec -- mix …`; the bare PATH is a
   stale global Elixir. The `specify` CLI at the pinned tag (`v1.4.2`) is
   needed on the host only to bootstrap a target repo (step 1 below).

---

## Run directory layout (012, store 018)

Working data lives in two places, keyed by **repository identity**
(`<repo-name>-<shorthash>`, derived from the target's `origin` remote — a repo
with no `origin` falls back to a local-path-derived id, `l:...`) and **run
scope** (a breakdown package slug, or the literal `ad-hoc`):

```text
~/.autonomous/                                  # config :autonomous_root (machine-global; default ~/.autonomous)
├── worktrees/<segment>/<feature_id>-<slug>/     # per-feature git worktrees (segment = <repo-name>-<shorthash>)
├── transcripts/<segment>/<scope>/conversations/… # live-conversation files (040), owner-only
└── instances/<segment>/                         # one per served target (031)
    ├── mnesia/                                  # config :store_dir — the ONE durable record (018)
    │                                            # runs, features, phase attempts, checkpoints,
    │                                            # escalations, remediation attempts, transcripts
    └── instance.lock, instance.json, cookie     # instance identity + flock

<target_repo>/specs/autonomous/                 # config :specs_root (in-repo, committed)
├── breakdown/<breakdown-slug>/NNN-slug.md       # feature files, one dir per package (§3)
└── ad-hoc/NNN-slug.md                           # single-spec-run seeds
```

**Nothing durable lives on disk under a feature id or a phase name anymore.**
Every phase attempt, checkpoint, escalation, remediation attempt, and
transcript is a row in the Mnesia store at `store_dir` (in the container
`~/.autonomous/instances/<segment>/mnesia`) — read it through
`Autonomous.{run_history/1, run_detail/1, transcript/1}` or the
console's `/runs` and `/runs/:run_id` views (see "Run history & detail" below),
never by grepping a file. The worktree itself still exists on disk (kept for a
non-`:done` outcome, removed on `:done`) but carries no state the orchestrator
reads back.

A **breakdown run** (`Autonomous.run/1`) selects one package by
`:slug`/`:package` opt, or — with none given — the sole package directory
under `specs/autonomous/breakdown/`; two or more with no selection is refused
loud (`{:error, {:preflight, {:ambiguous_breakdown_package, slugs}}}`). The
Trigger console view (`/trigger`) lists available packages and lets the
operator pick one before starting. A package literally named `ad-hoc` is
rejected (it would collide with the ad-hoc transcript segment).

A **single-spec run** (`Autonomous.run_spec/2`) is always ad-hoc
scope — its seed lands under `specs/autonomous/ad-hoc/`, never inside any
breakdown package, and its transcripts key off the literal `ad-hoc` segment.

**Migration note.** Nothing under the old paths (`../.speckit-worktrees`,
`<repo>/.speckit-transcripts`, `docs/breakdown`, and — pre-018 — `run.json`/
`checkpoint.json`/`NN-<phase>.md`/`pr.json` under `~/.autonomous/transcripts/`)
is moved, copied, or deleted — the new layout applies only to runs started
after upgrading. **Drain in-flight runs before upgrading**: a run's state
written under the pre-018 file scheme cannot be resumed once the store
replaces it (FR-037, clean break — no migration path). Pre-existing files
under the old paths may be deleted by hand once every run is drained; the
orchestrator never reads them.

---

## First run — detailed step by step

### 1. Bootstrap the target repo (once)

The orchestrator drives a **separate** target repo. Bootstrap it with the Spec
Kit scaffold, a real constitution, and a `.autonomous.toml`.

```bash
# Fresh target repo (a sibling dir, not inside the orchestrator repo)
mkdir -p /path/to/my-target && cd /path/to/my-target && git init -q
specify init . --integration claude
# (an existing repo: run the same `specify init .` in its checkout — never in a worktree)
```

`specify init` provides `.specify/` (templates + `.specify/scripts/*.sh`) and the
Spec Kit skills under `.claude/skills/`. **No orchestrator file is committed, and
none is written into a worktree**: a session's permissions (the orchestrator's permission
responder) and its Bash timeouts (`BASH_DEFAULT_TIMEOUT_MS` / `BASH_MAX_TIMEOUT_MS`,
derived per session from its deadline) travel on the session request itself, in
the request env (065: no inline `--settings`). A settings file is therefore not a way
to customize an orchestrator session. If the target has its own
`.claude/settings.json`, it is left untouched and never read. There is no
install step (`TargetPack.install/2` is gone).

### 2. Write a real constitution

Replace `.specify/memory/constitution.md` — remove the
`AUTONOMOUS_TEMPLATE` marker and write **checkable MUSTs** the analyze
gate can enforce (e.g. "monetary amounts stored/computed as integer cents;
floating-point money forbidden"). Vague principles cannot gate anything.

### 3. Add the feature breakdown

Put `NNN-slug.md` files in the target under `specs/autonomous/breakdown/<slug>/`
— `<slug>` is the package directory name (`run/1` selects a package by this
slug; see "Run directory layout" above). The filename's `NNN` is the only
ordering input (019); a `## Prerequisites` section is inert prose — see
`docs/breakdown-format.md`. **A breakdown that delegates a decision the sources
can't answer will stall `plan`/`clarify` — see "Decide the tech stack" below.**

### 4. Commit the target and preflight

```bash
cd /path/to/my-target && git add .specify .claude/skills specs && git commit -m "spec kit"
git push -u origin main
scripts/autonomous init --target /path/to/my-target   # opens a PR adding .autonomous.toml; merge it, then pull
```
```elixir
# preflight must be :ok before a run
Autonomous.TargetPreflight.verify("/path/to/my-target")   # => :ok
```
`verify` fails while the template constitution marker is present, if the
constitution is uncommitted, if `.claude/skills` is missing, or if the push
remote is absent. Nothing else
under `.claude/` is inspected. It runs on every `run/1`, `run_spec/2`,
`resume/2` and `continue_run/1`.

### 5. Point the orchestrator at the target + decide the tech stack

The target is the `--target` you pass to `scripts/autonomous`; the wrapper
exports it as `AUTONOMOUS_REPO` (a value in `.env` is ignored with a warning).

**Decide the tech stack (critical).** If the spec delegates language/format to
`plan` (most do), `plan` cannot proceed without one — with `plan_stack: []` it
stalls and the run false-greens (see Troubleshooting). Declare it in the target file:
```toml
# <target>/.autonomous.toml
[run]
plan_stack = ["Python 3 (standard library only: argparse, unittest; no deps)"]
```
(feature 059; or `config :autonomous, plan_stack: [...]` in `config/config.exs`). The file is read at
container start: edits apply after a restart. An invalid `[run]` value refuses the start (exit 2, every
violation listed). Run Detail and Configuration label each setting `run_option`, `recorded`, `file` or
`default`; a model edited live in the console shows `live edit`.

### 6. Start the run

```bash
scripts/autonomous shell --target /path/to/my-target
```

```elixir
iex> Autonomous.Telemetry.attach_default_logger()   # log phase transitions
iex> {:ok, _coord} = Autonomous.run()
```

`run/0` loads the backlog (raises only on numerically duplicate numbers) and
releases the first feature. Features run **one at a time**, in ascending
`NNN` order, each stacked on the previous feature's branch with a PR per
feature (019). The caller receives `{:run_complete, report}` when the run
drains.

**Environment variables** (`config/runtime.exs`) are read at boot in every env
except `:test`; in the container they come from `.env` and the wrapper:

| Variable | Effect |
|----------|--------|
| `AUTONOMOUS_REPO` | Target repo, set by the wrapper from `--target`. Required in `:prod` (raises at boot if unset). **Unset means the orchestrator points at itself and finds no backlog** — the console's package pickers then render empty. |
| `AUTONOMOUS_PR_BASE` / `AUTONOMOUS_PR_REMOTE` | Root base branch / remote for the PR stack (default `main` / `origin`). |
| `AUTONOMOUS_RUN_DEFAULTS` | Set by the wrapper from `[run]` in the target's `.autonomous.toml` (059); captured at boot and removed from the OS env. Do not set by hand. |

`AUTONOMOUS_PR_WORKFLOW` and `AUTONOMOUS_MAX_CONCURRENCY` are retired (019):
every run is stacked and sequential, so setting either, to any value, makes
boot raise naming the variable. `AUTONOMOUS_PLAN_STACK` is retired too (059): declare
`run.plan_stack` in `.autonomous.toml`; setting the variable, empty included, raises at boot.
`AUTONOMOUS_BUDGET_USD` and `AUTONOMOUS_CONTAINMENT_PROFILE` are retired (039):
setting either, to any value, makes boot raise naming the variable. Unset them.
Likewise `config :autonomous, budget_usd:`/`containment_profile:` raise at
start, and passing `budget_usd:` or `containment_profile:` to `run/1`,
`run_spec/2`, `resume/2`, `resume_run/1` or `continue_run/1` is refused before
any side effect:

```elixir
iex> Autonomous.run(budget_usd: 50.0)
{:error, {:preflight, [{:retired_option, :budget_usd}]}}
```

A Configuration-page (`LiveConfig`) change to the budget is refused the same
way, naming `budget_usd`; nothing is applied.

**More than one breakdown package.** With 2+ packages under
`specs/autonomous/breakdown/`, a bare `run/0` refuses rather than guessing:

```elixir
iex> Autonomous.run()
{:error, {:ambiguous_breakdown_package, ["001-mvp", "002-addons"]}}

iex> Autonomous.run(slug: "001-mvp")
```

The console's Trigger Run page supplies this from its package picker.

---

## Target file refusals (052)

- **Exit 83** — `autonomous: <target> has no .autonomous.toml`. The target checkout (not a
  worktree) lacks the file. Run `scripts/autonomous init --target <repo>` (see "Generate the first
  `.autonomous.toml`" below) or write it by hand with `version = 1` and commit it. Nothing was
  created; retry the start.
- **Exit 2, violations listed** — the wrapper prints every violation (key and reason), then
  `nothing was started; fix .autonomous.toml and retry`. Fix all of them, commit, retry. Also exit 2:
  `python3` missing or < 3.11 (`.autonomous.toml needs python3 >= 3.11 (tomllib)`).
- **Warning `.autonomous.toml differs from its committed version; using the working tree`** — the
  start proceeds with the checkout's working-tree file. Commit it (or discard the edit) so a
  worktree-based run and the checkout agree. A manager `files` entry that differs warns the same way.
- Only the operator's `--target` checkout is read; an edit inside a feature worktree is ignored.

## Single-spec run (no backlog required)

To drive **exactly one** feature from a free-text description — no
`specs/autonomous/breakdown/<slug>/NNN-slug.md` file to author, no
prerequisites to declare — use
`Autonomous.run_spec/2` instead of `run/1`:

```elixir
# inside `scripts/autonomous shell --target <repo>`
iex> {:ok, _coord} = Autonomous.run_spec("""
...> Add a health-check endpoint that returns service status and version.
...> """)
iex> Autonomous.print_status()
```

`run_spec/2` auto-assigns the feature id (one past the highest existing
breakdown id or `feature/NNN-*` branch) and derives a kebab-case slug from the
description, materializes it as a one-off breakdown seed inside the feature's
own worktree so the existing `specify` phase reads it unchanged, and runs the
feature through the same `Coordinator` a backlog run uses — so
every guarantee (clarify escalation, analyze halt, supersession drain-not-kill,
the target preflight, durable transcripts, worktree retention on a
non-`:done` outcome) applies identically. An empty or whitespace-only
description is rejected immediately with `{:error, :empty_description}` and
starts nothing.

Like `run/1`, it preflights the target and the publishing credentials, then pushes the branch and opens a
PR on `:done`. An ad-hoc feature branches from `pr_base` and is never a link in
the backlog chain.

### Attachments (047)

`run_spec/2` (and the console single-spec form) accept reference files — images
(PNG, JPEG, GIF, WebP), PDFs, and text/data (`.md .markdown .txt .csv .json`) — **at start only**:

```elixir
Autonomous.run_spec("Build the screen in the mockup", attachments: ["~/mock.png", "~/brief.pdf"])
```

- Validation is content-based (`Attachments.Sniff`): signature first, extension second.
  Every refusal is named per file (`{:error, {:attachments, [%{file:, reason:}]}}`); a
  refused start writes nothing.
- Limits (defaults): 10 files, **6 MB each**, 25 MB total. Do not raise the per-file limit past
  about 6.2 MB: a `Read` of a larger PDF/image puts a base64 line past the transport's 16 MiB
  ceiling and the session ends silently (live probe, 047). Override with
  `AUTONOMOUS_ATTACHMENT_MAX_FILES`, `AUTONOMOUS_ATTACHMENT_MAX_FILE_BYTES`,
  `AUTONOMOUS_ATTACHMENT_MAX_TOTAL_BYTES`; a bad value raises at first read.
- Files are committed by the orchestrator into `specs/<id>-<slug>/attachments/` before the
  seed, so they land in the feature branch and the PR. **Warning:** they are committed and
  pushed — do not attach secrets. The PR body lists them.
- Sessions open them with `Read`; the prompt names stored names only. An attachment a
  session cannot read becomes `## NEEDS HUMAN` at specify/clarify.
- `resume/2`, `continue_run/1` and a `resolve/1` re-run cannot add or change attachments
  (`{:unsupported_option, :attachments}`); at entry `FeatureRunner` verifies sha256 and fails
  with `attachments changed since the run started: …` on tamper.
- Conversation recordings replace base64 content with a `[application/pdf, 512 KB: binary
  content not recorded]` text block. Sessions' stream line limit is raised
  (`Config.session_max_line_bytes/0`) so a large PDF read does not kill the session.

See `specs/047-multimodal-single-spec/`.

### Start from a GitHub issue (051)

`run_spec/2` and the console single-spec form accept an issue of the **target repository**:

```elixir
Autonomous.run_spec("", issue: 42)        # also "#42" or the issue URL
```

- Description may be blank when `:issue` is set. The feature slug comes from the issue title
  (number fallback for a blank title). The seed carries the issue URL, title, labels and the
  capped, fenced body, then the operator text under `## Operator notes`. Every session gets a
  prompt block marking the issue content as third-party data.
- Read-only: one `gh api graphql` call (issue + default branch), orchestrator-side, with the
  boot-captured `gh` login (the PR credential; the push credential is not needed). Never run
  in a session; the orchestrator never comments on or edits the issue.
- Refusals leave nothing behind (no branch, worktree or run):

  | Cause | Refusal |
  |---|---|
  | not `42` / `#42` / issue URL | malformed reference |
  | other repository than `pr_remote` | names both repositories |
  | pull request number | not an issue |
  | closed issue | reopen or pick an open one |
  | unknown number | not found |
  | issue already started (unfinished feature, or `:done` with open/unknown PR) | names feature and run |
  | earlier non-done feature of this issue still has its kept worktree on disk | names the path; free it with `resolve/1` or `git worktree remove` (+ delete the branch) |
  | no `gh` login / `GH_TOKEN` | existing PR-credential remedy |
  | `gh` timeout or bad response | could not read the issue (detail masked) |

- PR body ends with `Closes #N` when the PR base is the repository default branch recorded at
  start; otherwise `Refs #N` plus a note to close the issue manually.
- `:issue` is refused on `run/1`, `resume/2`, `continue_run/1`, `resume_run/1`
  (`{:unsupported_option, :issue}`); resume/continue keep the recorded link.
- Run Detail shows an `issue` row linking to the issue.

See `specs/051-issue-single-spec/`.

### Fresh base (051)

A fresh feature (ad-hoc or first of a backlog) forks from `<pr_remote>/<base>`, not from the
target's local `<base>`, which nothing pulls and which can lag what merged upstream. `Worktree.refresh_base/2` fetches `pr_remote`
(bounded by `:refresh_base_timeout_ms`, default 30 s, via
coreutils `timeout`) and uses the remote-tracking ref when the local base is its ancestor or absent; a
failed fetch, a missing remote ref, or a local base with commits the remote lacks keeps the local base.
The spec number is allocated from that refreshed ref too. Disable with `config :autonomous,
refresh_base: false`.

See `specs/001-single-spec-run/quickstart.md` for the full validation walkthrough
(including the guarantee checks) and `specs/001-single-spec-run/contracts/run_spec.md`
for the interface contract.

---

## Bug fix from a report or an issue (070)

A second workflow, `assess → review → fix → test`, for one bug. It uses the Spec Kit `bug`
extension, which the target must have committed (autonomous never installs it):

```bash
specify extension add bug   # in the target checkout, then commit .claude/skills and .specify
```

### Start

```elixir
Autonomous.run_spec("add(2, 3) returns -1", workflow: :bugfix)
Autonomous.run_spec(nil, issue: 42, workflow: :bugfix)          # the issue is the report
Autonomous.run_spec("…", workflow: :bugfix, bugfix_max_attempts: 3)
```

Console: Trigger → single spec → *Kind of work* → *Bug fix*. `run/1` (backlog), `resume/2`,
`resume_run/1` and `continue_run/1` refuse `:workflow`. A missing bug skill is a preflight
refusal that names it; nothing is created.

Defaults in `.autonomous.toml` (all optional):

```toml
[run.models]
assess = "opus"
review = "opus"
fix = "sonnet"
test = "sonnet"

[run.bugfix]
max_attempts = 2        # 1 to 5; default 2
max_refixes = 1         # 0 to 3; default 1 (072); 0 = off, 070 routing
accept_deferred = false # 072: accept "verify after merge" deferrals; default off

[run.harness]
review = "claude"
```

### The four reports

Each attempt writes to `.specify/bugs/<id>-<slug>/` (attempt 2 and later add `-<n>`); all of
them stay on the branch.

| File | Written by | Read for |
|---|---|---|
| `assessment.md` | assess | verdict, severity, open questions |
| `review.md` | review (Opus, standing in for you) | approve or reject, reasons |
| `fix.md` | fix | applied / partial / not applied, deviations |
| `test.md` | test | result, and a pass for reproduction, new tests and regression suite |

`assess` and `review` may change nothing outside `.specify/bugs/`. A feature is done only when
`test.md` says `verified` **and** all three checks are recorded as `pass`; the pull request body
then has a `## Bug fix` section linking the four reports.

### Reassessment

A rejected review, a fix that asks for a new assessment, or a test that does not confirm starts
the next attempt at `assess`, with the earlier reports as evidence. After a failed fix or test the
attempt's source changes are reverted in one commit
(`speckit: <id> revert bugfix attempt <n>`); reports are kept. A rejection changed no source, so
nothing is reverted.

### Why it stopped

| Reason shown | Status | What to do |
|---|---|---|
| bug report assessed invalid | escalated | correct the report, or close the bug |
| needs human — open questions in the assessment | escalated | resume at `assess` with the answers as `prompt:` |
| fix reported partial / not applied | escalated | read `fix.md`; resume at `fix` with guidance |
| no fix held after n attempts; last: … | escalated | read the last reports; resume, or raise the limit and start again |
| needs human — missing dependencies | escalated | declare them in `.autonomous.toml` (list in the attempt's `needs-human.md`), restart, resume |
| could not revert the failed attempt | failed | repair the kept worktree before resuming |
| assess/review changed files outside the bug report | failed | inspect the kept worktree |

### Resume

```elixir
Autonomous.resume("003")                                   # checkpointed phase and attempt
Autonomous.resume("003", from: :review, prompt: "look at the parser")
```

`:from` takes `:assess | :review | :fix | :test` and applies to the checkpointed attempt; a
spec-driven phase is refused naming the bugfix phases. A drain ends the run at the next session
boundary; after a drain at a reassessment boundary, resume starts attempt n+1 without reverting
again.

**Guidance scope (072, FR-022).** Guidance given to `resume/2` or `continue_run/1` with `:prompt` on
a bug fix reaches only the sessions of the phase you resume, in the attempt you resume: resumed at
`test` of attempt 1, the `test` session and any re-fix `fix`/`test` of attempt 1 receive it; resumed
at `fix`, every `fix` session of that attempt does. No session of a later attempt receives it — a new
attempt starts from a reverted tree, and the earlier attempt's reports are its evidence.

### Why each attempt ended (072)

Every ended attempt's cause is recorded in the store (schema v14, `bugfix_outcomes`) and shown with
the same wording everywhere (`BugfixOutcome.cause_text/1`):

- Mission Control row and feature drawer: `attempt 2/3 · attempt 1 ended: <cause>`; a re-fix in
  progress adds `· re-fix 1/1`.
- Run Detail: `data-bugfix-outcomes` list, one entry per outcome (`attempt`, `refix`, `route`).
- Status report: the `bugfix:` line, extended with ` · attempt n ended: …` per outcome.
- Log: one info line per transition (`bugfix 014: attempt 1 ended (reassess): …`).
- Pull request body: `Earlier attempts:` list inside `## Bug fix`.

The text survives a console restart (rebuilt from the store); a pre-v14 record renders as before.

### Re-fix inside an attempt (072)

When `test.md` leaves only tests the fix itself added or changed non-passing — reproduction and
regression pass, `Reassess: no`, and every failing check names a `[fix-test: <path>]` that git
confirms is in this attempt's changes — the next session is `fix` again in the **same attempt**:
no revert, no new assessment. The failed reports are archived as `fix.refix-<k>.md` and
`test.refix-<k>.md` and kept on the branch. At most `run.bugfix.max_refixes` re-fixes (0–3, default
1) per attempt; once spent, or with `max_refixes = 0`, the 070 reassessment applies (the cause then
carries a `refix_spent` note when the bound was non-zero). Run option `bugfix_max_refixes:`.

### Verify after merge (072, opt-in)

With `run.bugfix.accept_deferred = true` (default `false`; run option `bugfix_accept_deferred:`),
a `test.md` whose reproduction and regression pass and whose every other non-passing check carries
`[deferred: <category> [<subject>]: <reason>]` (category `ci | production | repeated-runs |
external-service | environment`; `environment` needs a subject) ends the feature `:done` with a *verify after merge*
annotation: `done — verify after merge (<n> checks)` in the report, a `data-verify-after-merge`
block in Run Detail, and a `### Verify after merge` checklist in the pull request body. The status
stays `done`. A deferral is **refused** (and the attempt routes as in 070, with a `refused` note)
when the subject is a declared capability that is on (an `environment` deferral is never accepted
with `docker = true` — bring the service up through the engine), a project dependency the committed
manifest/lockfile declares, an unknown category, or a malformed marker; reproduction and regression
are never deferrable. With both settings at `0` / `false`, every report, prompt and record is
identical to 070/071.

## Stacked sequential PR workflow (always on)

Every run (019) builds features **one at a time** and opens a **pull request
per feature**. There is no switch and no concurrency knob — `:pr_workflow` and
`:max_concurrency` are retired and refused
(`{:error, {:preflight, [{:retired_option, key}]}}`). Three things hold:

1. **Sequential** — features build strictly in ascending `NNN` order, one at a
   time; `Release.next/3` never releases while another feature is running.
2. **Remote required** — `run/1` preflights that the target repo has the
   configured remote (`:pr_remote`, default `origin`) and refuses to start with
   `{:error, {:preflight, problems}}` if it is missing (or the constitution
   preflight otherwise fails).
3. **PR per feature** — when a feature reaches `:done`, its branch is pushed and a
   PR is opened. PRs are **stacked**: feature N branches from feature N-1's branch
   and its PR targets that branch (`001 → main`, `002 → feature/001`,
   `003 → feature/002`). Each PR carries a clean diff on top of its prerequisite;
   **you merge them bottom-up**.

Config knobs (`config :autonomous`, or `AUTONOMOUS_PR_BASE` / `AUTONOMOUS_PR_REMOTE`):

- `pr_base: "main"` — base branch for the first feature's PR.
- `pr_remote: "origin"` — remote to push to and preflight.

Prerequisites:

- The target repo has a remote (`git -C <repo> remote add origin <url>`); its base
  branch (`pr_base`) is pushed. Preflight: `TargetPreflight.verify(repo,
  check_remote: true)` must return `:ok`.
- Publishing credentials (feature 048): a usable SSH agent with a key (push over SSH) and a host
  `gh auth login` stored in `hosts.yml` (PRs), or `GH_TOKEN` as fallback. Preflight refuses with a
  `{:publish_credential_missing, :push | :pr, reason}` message (`no_agent`, `agent_no_keys`,
  `agent_unreachable`, `https_remote_no_token`, `no_login`, `keyring_only`); a refused
  `continue_run/1` leaves the run parked. Check the start-time `publishing:` line first;
  `--no-ssh-agent` skips both overlays. Keyring-only gh login cannot be mounted: use `GH_TOKEN`.
  Sessions never inherit these credentials. PRs are opened with `gh pr create`, which infers the
  repository from `origin`.

Notes:

- **Publish failure parks the run (027).** For a backlog feature, an empty
  branch, a failed `git push` or a failed `gh pr create` is normalised to
  `{:publish_failed, kind, detail}` and stops the chain exactly like any other
  non-`:done` terminal (`stopped_by` names the feature; nothing stacks on it).
  `continue_run/1` or `resume/2` on that feature is a publish-only route — no
  phase re-runs. An ad-hoc feature's publish failure only logs and finishes
  `:done`.
- A PR is opened **only on `:done`**. Escalated/halted/failed features keep their
  worktree/branch for you to resolve (see "Respond to an escalation"); the PR
  opens after you resolve and the feature reaches `:done` on a re-run.
- Only the facade path changes; the gates and transcripts behave exactly as
  documented elsewhere.

---

## Watch a run

```elixir
iex> Autonomous.print_status()
FEATURE  STATUS    ELAPSED
001      done      12.4s
002      running   3.1s
003      pending   -

totals: done=1  running=1  pending=1
spend:  $4.20
state:  running
```

- Phase transitions are logged (attach the default logger); telemetry is emitted
  under `[:speckit, :phase, …]` and `[:speckit, :feature, :terminal]`.
- **Transcripts live in the store, not on disk (018).** Every phase attempt's
  transcript survives worktree teardown on `:done`, retrievable on demand:
  ```elixir
  {:ok, detail} = Autonomous.run_detail(run_id)
  attempt = detail.features |> Enum.find(& &1.feature_id == "003") |> Map.fetch!(:phase_attempts) |> List.last()
  {:ok, %{body: body}} = Autonomous.transcript(attempt.transcript_ref)
  ```
  or browse them in the console's run detail view (`/runs/:run_id`) or the
  Transcripts view (`/transcripts`) — never by reading a file.
- Rough cost: a full 7-phase feature build runs **~$10–12** (`clarify` and
  `implement` dominate). Spend is informational — see "Cost reporting".
- **Two numbers, not one (022).** `print_status`, the console, and a feature's
  PR body all show `number` (the wave-local id — record key, operator label,
  breakdown filename) *and* `spec_number` (repo-monotonic — governs only the
  spec directory, the branch name, and artifact resolution). They coincide for
  a run's first wave and diverge from wave 2 on; `spec_number` reads "not
  allocated" until the feature's first phase runs. See the next section for
  why the split exists.

---

## Verify a completed feature (do not trust `:done` alone)

`:done` means every phase returned a success *result event* — **not** that each
phase did its job. A phase that hits a blocker it can't escalate (e.g. `plan`
with no stack, or a denied Bash script) can return `:ok` while producing no
files: a **false-green**. Always verify the output:

```bash
T=/path/to/my-target
# 1. The pipeline commits generated artifacts to the branch on every terminal
#    (Worktree.commit), and Spec Kit's implement self-commits too. Inspect it:
git -C $T log --oneline feature/NNN-slug
git -C $T ls-tree -r --name-only feature/NNN-slug | grep -vE '\.specify/|\.claude/'

# 2. Confirm the planning + code artifacts actually exist:
#    specs/NNN-slug/{plan.md,tasks.md,data-model.md,contracts/}  AND source code.
#    If only spec.md + checklists exist -> plan/tasks/implement no-opped.

# 3. Run the generated tests (src-layout example — adjust per stack):
git -C $T worktree add /tmp/verify feature/NNN-slug
cd /tmp/verify && PYTHONPATH=src python3 -m unittest discover -s tests
git -C $T worktree remove --force /tmp/verify
```

If plan/tasks/implement produced nothing, read that phase's transcript for the
blocker — usually a missing tech stack or a Bash approval denial:

```elixir
{:ok, detail} = Autonomous.run_detail(run_id)
plan_attempt = detail.features |> Enum.find(& &1.feature_id == "NNN") |> Map.fetch!(:phase_attempts) |> Enum.find(& &1.phase == :plan)
{:ok, %{body: body}} = Autonomous.transcript(plan_attempt.transcript_ref)
IO.puts(body)
```

or open `/runs/:run_id` in the console and expand the feature's `plan` attempt.

---

## Respond to an escalation

A feature that emits the `## NEEDS HUMAN` heading at `clarify` ends `:escalated`;
its worktree is **kept**. The report lists it under `escalated`; a backlog run
parks there, and no later feature starts until you decide (see "Parked runs").

**Escalations can span multiple rounds** — answering one round's questions can
expose the next round's second-order questions (e.g. deciding a date sort key
opens "does `add` take a date input?"). This is the gate converging, not a
failure.

1. **Read the escalation.** The clarify transcript (via `transcript/1`/the
   console's `/runs/:run_id` or `/escalations` view — see "Watch a run" above)
   and the spec's `## NEEDS HUMAN` section. Each item lists a precise question
   and the options considered.
2. **Answer in the BREAKDOWN, not just the spec.** A re-run's `specify`
   regenerates `spec.md` from the breakdown, so spec-only edits are discarded.
   Put the decisions in `specs/autonomous/breakdown/<slug>/NNN-slug.md` under a `## Decisions`
   section (the parser reads only the filename and title, so this is safe). Make each decision specific and testable.
3. **Commit on the feature branch** (`feature/NNN-slug`) — the kept worktree is
   already on it:
   ```bash
   git -C <kept-worktree> add specs/autonomous/breakdown/<slug>/NNN-slug.md && git commit -m "resolve H-… for NNN"
   ```
4. **Free the worktree** (the branch commit is preserved):
   ```elixir
   iex> Autonomous.resolve("NNN", decision: :continue)
   ```
   With a parked run the `:decision` is required (`:continue` re-runs the
   feature in the same run, `:end` closes the run). With no parked run,
   `resolve("NNN")` only frees the worktree; then call `Autonomous.run()`.
5. **Re-run.** The feature reuses its branch and re-runs from the start. For a targeted restart at the checkpointed phase
   instead, see "Resume a halted/escalated feature (mid-pipeline)" below.
   With the decisions now in the breakdown, `clarify` should default/resolve
   and the run continues with the next feature. If a **new** round of questions appears, repeat
   1–5.

---

## Interactive clarify (029)

By default a `## NEEDS HUMAN` at `clarify` behaves exactly as above: the
feature escalates, its worktree is kept, and the run parks until an operator
resolves it. **Interactive clarify** is an opt-in per-run mode that answers
those questions live, inside the run, instead of parking it.

**The three settings** (Trigger Run page's **Interactive clarify** control
group, or the equivalent `Autonomous.run/1` opts):

- **Interactive clarify** — on/off, default **off**. Off is byte-identical to
  today's escalate-and-park behavior.
- **Answer timeout** — minutes an operator has to answer before the round
  times out. Default 30 minutes; range 1–1440 (1 minute to 24 hours).
- **Max rounds** — maximum question rounds per feature. Default 3; range 1–5.

```elixir
iex> Autonomous.run(
  interactive_clarify: true,
  clarify_answer_timeout_s: 1800,
  clarify_max_rounds: 3
)
```

Out-of-range values are refused before any run starts (`Coordinator`, store
row) — same discipline as the auto-remediation-exhaustion-policy check below.
A resumed run reuses its recorded settings unless the operator overrides them
on `resume/2`.

**While waiting.** With the switch on, a clarify gate that finds `## NEEDS
HUMAN` puts the feature in a new non-terminal status, **awaiting answers**,
instead of escalating: no model session runs, no cost is reserved, the
worktree stays live, the run does not park, and the feature still counts as
the run's one in-flight slot (nothing downstream releases). "Awaiting
answers" shows as a distinct status everywhere status is shown — the console
(`Mission Control`, `/runs/:run_id`, and the in-flight listing), the iex
status table (`Autonomous.print_status/0`), and the run report —
each with elapsed wait and time left before timeout.

**Answering surfaces:**

- **Console** — the feature's `/runs/:run_id` panel updates live (no manual
  refresh) with the pending round's questions. Numbered questions (`Q1..Qn`,
  the reviewer's required format under `## NEEDS HUMAN`) each get their own
  answer field and, where the reviewer gave one, a one-click "use
  recommended default" — a blank field with a default takes it; a question
  with no default must be answered before submitting. Unstructured
  free-text `## NEEDS HUMAN` bodies get a single answer field for the whole
  block.
- **iex**:
  ```elixir
  iex> Autonomous.pending_questions()
  # => [%{feature_id: "NNN", round: 1, max_rounds: 3, questions: [...], deadline_at: ~U[...]}]

  iex> Autonomous.answer("NNN", _seq = 1, %{"Q1" => "yes", "Q2" => "no"})
  :ok
  ```
  A single free-text answer (unstructured round) is a plain string instead of
  a map. Answers submitted against a round that is no longer current
  (already answered, timed out, or superseded) are rejected with
  `{:error, {:stale_round, outcome}}` and have no effect.

On accepted answers the system records them against the round and re-runs
`clarify` with the answers supplied as authoritative operator input, folded
into the spec's clarifications. If `## NEEDS HUMAN` is resolved the feature
continues to `plan` in the same run — no parked run, no manual resume. If it
persists and rounds remain, a new round begins (questions shown again, round
number advanced).

**Every fallback that is not an answer ends the wait the same way today's
escalation already does** — feature escalates, worktree kept, run parks —
differing only in the recorded reason:

| Fallback | Trigger | Recorded reason |
|---|---|---|
| Timeout | Answer timeout elapses with no submission | answer window expired |
| Rounds exhausted | Round limit reached and `## NEEDS HUMAN` still present | rounds exhausted |
| Drain | A superseding run asks this repository's worker to drain | drained (never waits the full answer timeout — same drain-don't-kill bound as any other in-flight session) |
| Restart | The orchestrator process restarts while a feature awaits answers | the wait does not survive a restart; on recovery the feature is treated as escalated at clarify, pending questions preserved, the existing resume path applies |

(A pre-039 record may still show a round ended by `breaker`, from the retired
cost breaker; it loads and renders as recorded.)

Every round — questions asked, answers given (or the fallback outcome), and
timestamps — is recorded in the feature's run history and visible in the
`/runs/:run_id` detail view and the report, even across the fallbacks above.

---

## Auto-remediation and the exhaustion policy (017, 021)

Before the `analyze` gate decides, a bounded corrective loop MAY retry
findings at or above a configured severity threshold (default High), up to a
per-run attempt limit (default 2). The Trigger Run page's **Analyze
auto-remediation** control group sets this per run: the switch, the severity
threshold, the attempt limit, and — as of feature 021 — **On exhaustion**, a
fourth control choosing what the gate does if the loop spends its full
attempt budget and a High finding is still there:

- **escalate** (default) — the feature ends `:escalated`, exactly as it would
  with the loop off. Nothing about this changes.
- **proceed** — the feature advances past the residual finding instead, and
  finishes the pipeline unattended. What it advanced past is recorded and
  surfaced in three places: the run's final report (an `advanced: NNN, …`
  line), the console's `/runs/:run_id` feature panel (an "Advanced with
  unresolved findings" block, listing the policy, attempts consumed, and each
  finding), and the feature's pull request body (an "Advanced with unresolved
  analyze findings" section naming the same findings). **Review that PR
  section before merging** — the findings are unresolved in the branch by
  definition, and this is the last point a human sees them.

As of constitution 4.0.0 this control governs **Critical** too, on exactly the
same terms. The severity threshold still cannot reach a Critical — it is the
ceiling of the order — so the only combination that advances past one is an
enabled loop that spent its full attempt budget on that finding *and* an
explicit `proceed`. Anything else halts: loop off, attempts remaining, or the
default `escalate`. When it does advance, the PR body says so in those words —
the note names it as a constitution Critical advanced past, and states that no
automated gate remains in front of it. Treat that PR as the review it is.

`iex`-driven runs pass the equivalent opt:

```elixir
iex> Autonomous.run(auto_remediation_exhaustion_policy: :proceed)
```

An unrecognized value (either surface) is refused before any run starts — no
`Coordinator`, no store row — naming `auto-remediation-exhaustion-policy` as
the offending setting. A run started with nothing set, or with `:escalate`
explicit, behaves byte-for-byte like a run before feature 021 existed; the
default never changes just because a previous run chose `:proceed` (each
launch re-reads the configured default).

---

## Harness routing per phase (066)

Each session runs on a *harness* (a coding-agent CLI behind `jido_harness`). Everything the orchestrator knows
about one harness is one description file under `priv/harnesses/<name>.json` (only `claude.json` ships; test-only
extras live in `test/support/harnesses/`). `AUTONOMOUS_HARNESS_DIRS` adds directories for the host validator.

Route keys: `specify clarify plan tasks analyze implement converge describe remediation auto_remediation`
(`init` is chosen by `scripts/autonomous init --harness`, never by the file).

```toml
[run.harness]
default = "claude"      # optional; every key without its own route
implement = "claude"    # optional, any routable key

[run.models]
implement = "sonnet"    # validated against the harness that implement routes to
```

- **Precedence** per key: run option `harness: [default: "...", implement: "..."]` (`run/1`, `run_spec/2`,
  `resume/2`, `continue_run/1`) > recorded checkpoint > file > `claude`. Unlike models, routes are
  checkpointed: a file edit does not move a resumed feature to another harness; a resume run option does.
- **Refusals** happen before anything is created: an unknown harness, a model the routed harness does not accept,
  `run.harness.init`, a routed harness whose integration directory is missing from the target
  (`harness <label>: <dir> missing in the target; install it with: <hint>`), or without usable credentials
  (`harness <label>: no usable credentials`; a host run warns instead, because a keychain login is invisible to a
  file check). `continue_run/1` refused after a new route leaves the run parked and unchanged.
- **Where to look.** Run Detail shows the harness of every attempt next to its model (an attempt recorded before
  066 reads `Claude Code`); Configuration lists every route with its source (`file` or `default`) and offers the
  routed harness's own models (free text checked against its pattern when it lists none). The run report gets a
  `harnesses:` line per feature, and the PR body a `## Harnesses` section, only when some attempt ran on a
  harness other than `claude`.
- **`:models` defaults moved.** The per-phase model defaults are now each harness's own
  (`models.defaults` in its description), no longer in `config/config.exs`. An app-env `:models` override is an
  explicit choice and is validated against the harness each phase routes to.
- `run.harness` never enters the image plan hash: a routing-only edit reuses the image. Store schema v12 records
  the harness per attempt.

Smoke: `scripts/container-smoke.sh harness-routing`. See `specs/066-harness-routing-per-phase/`, `docs/harness-contract.md`.

## Resume a halted/escalated feature (mid-pipeline)

`Autonomous.resume/2` restarts a previously-escalated or halted
feature at its checkpointed phase, reusing (or recreating) its existing
branch — the mid-pipeline counterpart to `resolve/1`'s full restart from
`specify`.

1. Fix the root cause on the feature branch (the same worktree/branch
   `resolve/1` would target) and commit.
2. Resume from the checkpointed phase:
   ```elixir
   iex> Autonomous.resume("003")
   ```
   By default this restarts at whichever phase was checkpointed when the
   feature last halted or escalated — not from `specify`.

### Options

- `:prompt` — inject operator guidance into the resumed phase as
  `resume_prompt`:
  ```elixir
  iex> Autonomous.resume("003", prompt: "use Decimal for money, not float")
  ```
- `:from` — override the start phase, restarting earlier than the checkpoint.
  Reach for this when the fix touches an upstream artifact the checkpointed
  phase alone won't pick back up:
  ```elixir
  iex> Autonomous.resume("003", from: :plan)
  ```
- Both together:
  ```elixir
  iex> Autonomous.resume("003", from: :plan, prompt: "re-plan around the money fix")
  ```

`resume(id)` alone is the canonical, self-sufficient form: identity (`slug`,
`path`) is recovered from the checkpoint itself, so no hand-typed `%Feature{}`
and no loadable backlog are required. Passing `:features` (an explicit list,
or a working `load_backlog/0`) still works and takes precedence over
checkpoint identity when both name the same id — kept for backward
compatibility, not required for a normal resume.

All other options (`:runner`, `:owner`, …) pass through unchanged to `run/1`;
a caller-supplied `:runner`/`:executor` wins over the injected resume
runner/executor. Retired options (`:pr_workflow`, `:max_concurrency`,
`:budget_usd`, `:containment_profile`) are refused here too.

### Run context reapply

The checkpoint also records the run-shaping settings in effect when the
feature was originally started — `plan_stack`, `pr_base`, `pr_remote`, the
five `auto_remediation*` keys and the interactive-clarify keys — and
`resume/2` reapplies them, so a resumed run re-executes under its original
shape even if the live environment/Config has since changed (e.g. the run was
started with a `plan_stack` that `.autonomous.toml` no longer declares). Precedence, fixed:

**explicit `resume/2` option > recorded checkpoint context > live Config/default**

```elixir
# Checkpoint recorded plan_stack: ["Python 3 (standard library only)"] — resume
# hands plan the same stack even if run.plan_stack is now removed from the file:
iex> Autonomous.resume("003")

# Override deliberately — explicit opt beats the recorded value:
iex> Autonomous.resume("003", plan_stack: ["Go 1.26"])
```

A setting missing from the checkpoint (old checkpoint written before this
feature, or a partial record) falls back to live `Config` and logs which
settings fell back:

```text
feature 003 resume: no recorded context for [:plan_stack, :pr_base, :pr_remote] — falling back to live Config
```

A pre-039 record's `budget_usd`/`containment_profile` settings still load;
they are ignored on resume and hidden from the Run Detail settings view.

No crash either way — a resume never fails because context is missing, only
because identity/checkpoint/phase is invalid (see the table below).

### `resolve/1` vs `resume/2`

- Use **`resume/2`** when a checkpoint exists and the fix is local to one
  phase's inputs — it restarts only the checkpointed (or `:from`-overridden)
  phase, not the whole pipeline.
- Use **`resolve/1`** when the fix must regenerate upstream artifacts (e.g.
  `spec.md` itself, via a `specs/autonomous/breakdown/<slug>/NNN-slug.md` decision — see
  "Respond to an escalation" above), or when the checkpoint is missing or
  corrupt.

`resume/2` never starts a run on an unsafe precondition — each case fails
closed with a distinct error and no run:

| Returned | Meaning |
|----------|---------|
| `{:error, {:unknown_feature, id}}` | feature id not in the backlog |
| `{:error, :no_checkpoint}` | feature never checkpointed → use `resolve/1` |
| `{:error, :corrupt_checkpoint}` | checkpoint unreadable → use `resolve/1` |
| `{:error, {:unknown_phase, term}}` | bad `:from` (or corrupt stored phase) |

---

## Resume a whole crashed run

`resume/2` above fixes one feature. If the orchestrator process itself
crashed (BEAM node died, machine restarted) mid-run, the whole backlog needs
reconstructing: some features `:done`, one `:running` when the crash hit, the
rest still `:pending`. That's what `Autonomous.resume_run/1` and
`resumable_run/0` are for.

Recovery relies on the one durable store record (018) — every phase attempt,
checkpoint, escalation, and remediation attempt for the run — plus git commits
in each feature's worktree/branch as corroborating evidence
(`Recovery.reconcile_run/2`). There is no separate on-disk manifest/checkpoint
file to go stale or disagree with the store; a disagreement between the store
and git evidence surfaces as a `Recovery.Report` conflict rather than being
resolved silently.

**Per-phase checkpoint + commit.** `FeatureRunner` records a checkpoint
(`status: :in_progress`, `last_completed_phase:` the phase that just
finished) in the same store transaction as the phase attempt, and commits the
worktree, after **every** phase — not only on a gate divert. On `:done` those
per-phase commits are squashed into one clean commit (`Worktree.squash/3`); a
kept terminal (`:escalated`/`:halted`/`:failed`) keeps them as the post-mortem
trail.

**Operator flow (boot → detect → resume):**

1. **Detect.** After a crash, before touching anything, check whether a run
   is resumable — this starts no work:
   ```elixir
   iex> Autonomous.resumable_run()
   {:ok, %{report: %{...}, statuses: %{...}, resume_phases: %{...}, gap_possible?: false}}
   # or :none — every feature was already terminal/diverted, nothing to resume
   # or {:error, :no_manifest} / {:error, :corrupt_manifest}
   ```
   `gap_possible?: true` means a persistence-failure halt may have left the
   record incomplete (see "Persistence failure" below) — the same crash, plus
   a warning to double-check evidence against the store before trusting it.
2. **Resume explicitly.** Recovery is operator-initiated — it is never
   triggered automatically on boot, because resuming spends money (FR-014):
   ```elixir
   iex> Autonomous.resume_run()
   {:ok, coordinator_pid}
   ```
   This reconstructs `{features, statuses}` from the store's run record —
   `:done` and gate-diverted features are kept as-is and never re-run;
   `:running` (interrupted) and `:pending` (never released) features reset to
   `:pending` and release in the normal ascending-`NNN` order, one at a time. A
   checkpointed feature resumes at the phase after its
   `last_completed_phase` (reusing `resume/2`'s machinery internally,
   including `Worktree.restore/1` to discard any uncommitted partial output
   the crash left behind); a never-started feature runs fresh from `specify`.
   Continues the **same `run_id`** — never opens a new run, so spend stays
   attributable across the resume.
3. **Cost continuity.** Before any wave releases, `resume_run/1` restores the
   `Ledger`'s committed spend from the run's recorded cost-entry roll-up
   (FR-012) — never from zero — so the reported spend covers the whole run.
   The figure is informational; it never stops the resumed run.
4. **Run-shaping context.** The resumed run re-executes under the store's
   recorded `plan_stack`/`pr_base`/`pr_remote`/`auto_remediation*`/
   interactive-clarify settings (captured once at `open_run`, in `speckit_run_settings`
   — not re-recorded on every checkpoint), not live `Config` defaults — same
   explicit-opt > recorded > live-Config precedence as `resume/2` (FR-007).
5. **Guard against clobbering a live run.** If a `Coordinator` is already
   alive and unfinished, `resume_run/1` (and `resume/2`, `continue_run/1`)
   refuses:
   ```elixir
   iex> Autonomous.resume_run()
   {:error, {:active_run, #PID<0.123.0>}}
   ```
   Pass `force: true` only when you're certain the live process is stuck, not
   genuinely still working. **026:** the same refusal fires even with no
   live `Coordinator`, if a worker is still registered for the repository
   (`pid` is then the worker's, not the Coordinator's) — the Coordinator can
   die while its worker keeps writing, and the guard closes that gap too.
   With `:force`, the guard stops the Coordinator (if any) and then drains
   every registered worker — see "Supersession drains before it supersedes"
   below for what that means and how it can time out.

**Supersession, not a single slot.** A fresh `run/1` opens a new store record
and supersedes whatever prior in-flight run exists for the same repository
(`FR-023/FR-034`) — the superseded run's non-terminal features are marked
`:ended_by_supersession` and the run itself stays in the store, retained and
distinguishable from a normal completion. Unlike the pre-018 single manifest
slot, **every prior run is retained** — see "Run history & detail" below to
review any of them, not only the most recent.

The console's Trigger Run page confirms supersession (033): when a run is
in flight for the repository, Start shows an inline two-step confirm naming
the run it will supersede; nothing starts until the operator confirms.

### Supersession drains before it supersedes (026)

Superseding a run used to stop only the prior run's `Coordinator` — the
`RunnerSup` task actually driving a feature (a live `claude` session,
mid-worktree-write) was never touched, so a fresh `run/1` could release the
same feature into the same worktree while the old session was still writing
(incident `r000002`). A fresh `run/1` now:

1. stops the prior `Coordinator` (as before), then
2. **drains** every worker still registered for the repository — each one is
   asked to stop at its own next phase/chunk/remediation boundary (after that
   boundary's attempt, checkpoint, and transcript are already recorded) and
   given up to its own session deadline (plus grace) to exit on its own —
   **never** killed from outside (an outside kill orphans the `claude` CLI
   process), then
3. only once every worker has exited does it supersede the prior record and
   start the new one.

With no worker registered this adds no wait at all. If a worker doesn't exit
within its bound, `run/1` (and `run_spec/2`, and `guard_active_run/1`'s
`:force` path above) returns instead of superseding anything:

```elixir
iex> Autonomous.run(features: my_features)
{:error, {:drain_timeout, [%{feature_id: "003", run_id: "r000009"}]}}
```

Nothing was started and the prior run record is untouched — safe to inspect
(`Autonomous.workers/0`, below) and retry. A drained worker's own
feature row is left `:running` (not marked terminal) — the *new* run's
supersession is what later marks it `:ended_by_supersession`, exactly as if
the drain had never happened; look for
`[:speckit, :feature, :drained]` in the logs (distinct from
`[:speckit, :feature, :terminal]`) to confirm a feature exited this way
rather than genuinely halting.

**`Autonomous.workers/0`, `workers/1`** — read-only, answers "is
anything still in flight?" truthfully even with no live `Coordinator`:

```elixir
iex> Autonomous.workers()
[%{pid: #PID<0.456.0>, feature_id: "003", run_id: "r000009", deadline_at: ~U[...]}]

iex> Autonomous.workers("other/repo")
[]
```

For the single-feature case (one feature stuck, rest of the run fine), reach
for `resume/2` (previous section) instead of `resume_run/1` — restarting the
whole run to fix one feature is unnecessary churn.

### Drain stops at the end of the current session (069)

A drain never starts another session. It waits for the session in flight, including one that
hit its deadline, then stops: implement chunk re-dispatches (continuation, transient retry,
background retry), the phase-level retry in `PhaseStep`, the analyze/remediation loop and the
pre-phase remediation retry all end the feature `{:halted, :superseded}` instead of retrying.
A real failure (branch drift, session death, missing dependency, stuck task phase, session
ceiling) keeps its own reason even with a drain pending. `resume/2` restarts at the
checkpointed phase.

### Persistence failure (018)

If the store itself becomes unwritable mid-run (disk full, permissions
changed), the run **drains, never kills mid-phase**: the in-flight phase
finishes, its result is attempted-written, and only then does the feature halt
with a persistence-failure reason — the same drain-don't-kill invariant
supersession uses. Check `Store.Health.status/0` to see a failure the moment
it's recorded:

```elixir
iex> Autonomous.Store.Health.status()
{:failed, reason, at}   # or :ok
```

`run_history/1` shows a run drained this way with `record_complete?: false`,
and `resumable/1`'s `gap_possible?: true` flags it on the next resume. Restore
writability, then `resume_run/1` continues the same run id from its last
recorded position.

---

## Parked runs (019)

Every run is a single stacked sequential chain — one feature at a time, in
ascending numeric order. When a feature reaches a non-done terminal state
(`:escalated`/`:halted`/`:failed`) and nothing else is in flight, the chain
**stops** and the run is **parked**: `:in_flight -> :parked`, recording which
feature stopped it and why (`stopped_by`/`stopped_reason`). This is distinct
from a crash or supersession drain (which leaves the run `:in_flight` for
`resume_run/1`) — parking is specifically the
stop-on-first-broken-link outcome, and it is never automatic to resolve:
the system never decides on the operator's behalf.

**A parked run blocks new work for its repository.** Both `run/1` and
`run_spec/2` refuse while one exists, naming it and both ways out:

```elixir
iex> Autonomous.run()
{:error, {:parked_run, "r000007", [:continue, :end]}}
```

**Resolve it — pick one:**

1. **Continue** the chain — re-runs the stopping feature at its checkpointed
   phase (same machinery as `resume/2`), then releases the remainder in
   order, under the **same `run_id`**:
   ```elixir
   iex> Autonomous.continue_run()
   {:ok, coordinator_pid}
   # or {:error, :no_parked_run} / {:error, {:active_run, pid}} / a preflight error
   ```
   Accepts the same per-feature options as `resume/2` (`:prompt`, `:from`,
   `:remediation_prompt`, `:remediation_model`, `:from_task_phase`, `:force`),
   plus every `run/1` option except the four retired ones (`:pr_workflow`,
   `:max_concurrency`, `:budget_usd`, `:containment_profile`). If the stopping
   feature breaks again, the run parks a second time with the new reason
   recorded distinctly from the first.
   **A refused continue changes nothing (035).** The `:parked -> :in_flight`
   flip happens only after every refusal check has passed (guard, capacity,
   resume checks, target preflight), immediately before the stack tracker and
   Coordinator start. Any `{:error, reason}` before that leaves the run
   `:parked` with the same `stopped_by`/`stopped_reason`, nothing running, and
   the reason is the same term as before. Fix the cause and call
   `continue_run/1` again. Reconciliation corrections (e.g. a feature the
   evidence shows `:done`) are likewise deferred until after the flip, so a
   refused attempt writes no feature rows.

   **Restore failure.** If the flip succeeded but the Coordinator then failed
   to start *and* putting the run back to `:parked` also failed, the call
   returns `{:error, {:continue_restore_failed, reason, restore_error}}`, logs
   both at `error`, and annotates the run (`continue_restore_failure`, shown
   as a block in Run Detail). The run is then `:in_flight` with nothing
   running: recover it with `Autonomous.resume/2` (a successful start clears
   the annotation) or close it with `end_run/1`.

   **Limits.** A BEAM crash between the flip and the Coordinator start leaves
   the run `:in_flight` with nothing running — the pre-035 orphan shape, still
   recovered via `resume/2` (research R6). `:force` overrides the active-run
   guard and sits outside the concurrent-continue guarantee (R3).

2. **End** the chain — closes the run out without releasing anything further:
   ```elixir
   iex> Autonomous.end_run()
   {:ok, run_summary}
   # or {:error, :no_parked_run}
   ```
   `state: :parked -> :completed`, `outcome: :ended_by_operator`; every
   still-`:pending` feature is written `:never_started` in the same
   transaction. `stopped_by`/`stopped_reason` are retained, so the closed
   record still says what stopped the chain. `run/1` for the repository is
   accepted again immediately afterward.

**Via `resolve/2`.** When the repository has a parked run, `resolve/2` gains
a required `:decision`, frees the stopping feature's worktree and records its
escalation resolution first, then dispatches to whichever of the above you
chose:

```elixir
iex> Autonomous.resolve("003", decision: :continue)
iex> Autonomous.resolve("003", decision: :end)
iex> Autonomous.resolve("003")
{:error, :decision_required}   # nothing changes — the choice is never made for you
```

With no parked run, `resolve/1` behaves exactly as before and `:decision` is
not required.

**In the console**, Mission Control (`/`) shows a parked banner naming the
stopping feature and reason with both actions as buttons; Run History (`/runs`)
and Run Detail (`/runs/:id`) render `:parked` distinctly from `:in_flight`/
`:completed` and list never-started features as such.

### Publish failure parked the run (027)

A backlog feature's publish can fail three ways, all normalized to the same
`{:publish_failed, kind, detail}` terminal reason and rendered verbatim by
`PublishOutcome.describe/1` (Mission Control banner, Run Detail header, Runs
row, and `Report.format_reason/1` all use it):

- `:empty_branch` — the feature's branch has no commits beyond its base
  (checked via `git rev-list --count` **before** any push or `gh` call, so a
  no-op session never opens a PR for nothing)
- `:push_failed` — `git push` was rejected; `detail.output` carries the
  verbatim git output
- `:pr_failed` — `gh pr create` exited non-zero; `detail.output` carries the
  verbatim `gh` output

A backlog feature's publish failure **parks the run** the same way any other
non-done terminal does (see Parked runs above): `stopped_by` names the
feature, `stopped_reason` is the `{:publish_failed, kind, detail}` tuple, the
stack is **not** advanced onto that feature's branch, and no downstream
feature is released. An ad-hoc feature's publish failure does not park
anything — it logs, emits `[:speckit, :publish, :failed]`, and the feature
still finishes `:done` (ad-hoc features aren't part of a stacked chain).

**Resolve it** — same `continue_run/1` / `end_run/1` choice as any parked run.
Continuing a publish-only failure is cheap: no phase re-runs. If a `pr_url`
was already recorded (the push/PR itself succeeded but something after it
didn't), the publisher is skipped entirely on continue. Otherwise it retries
push + `gh pr create` from the existing branch, then the chain resumes as
normal with the next feature's base set to this branch.

`resume/2`/`continue_run/1` on a publish-failed feature is publish-only by
design — passing `:from`, `:prompt`, `:from_task_phase`,
`:remediation_prompt`, or `:remediation_model` returns
`{:error, {:publish_only, feature_id}}` rather than silently ignoring the
option, since none of them make sense when no phase is being re-run.

### Branch drift fails the phase that caused it (027)

Every session that drives a phase, an implement chunk, or a remediation
attempt checks its `git` branch **immediately after the session ends** — the
first check `RunFeaturePhase`/`RunAutoRemediation`/`RunRemediation` run,
ahead of even the incomplete-session gate. If HEAD is not the branch the
worktree was checked out on (a detached HEAD, or a different named branch —
whether from a model running `git checkout -b`, `git switch`, or the target's
own tooling), the phase fails immediately with
`{:branch_drift, phase, %{expected: branch, observed: observed}}`, rendered
by the same `PublishOutcome.describe/1` used above.

Drift is a **hard failure, never retried** — `PhaseStep.retry_reason/1`
checks for `branch_drift` before any other retry condition, including the
usual transient-error retry. The worktree is kept for post-mortem, but no
commit is made on either branch: the feature's own progress on the stray
branch (if any) and the orchestrator's branch are both left exactly as the
drifting session left them, so nothing is silently merged or lost.

Fix by inspecting the transcript for what caused the checkout (the 027
Background incident was `git.commit` extension tooling defaulting to a
generated branch name instead of reusing the checked-out one — see the
`specify`'s `GIT_BRANCH_NAME` pin below, US3, which mitigates this for
targets carrying that extension), then `resolve/1` the feature and re-run
from the drifted phase.

### "unmigrated_schema" — recompiled under a running node

```
{:damaged, {"o:repo", "r000001", "002"}, {:unmigrated_schema, :speckit_feature_run, [...15], [...14]}}
```

Nothing is corrupt. `Schema` gained an attribute and the project recompiled, so
the running node expects a shape the tables on disk do not have — no reboot, so
no migration ran. In dev this needs no deliberate act: recompiling is enough for
the code reloader to swap `Schema` in, and every read of that table then fails
against intact rows. A live run can lose features to it.

**Restart.** `Store.Boot` applies the pending migration and the reads recover.
Nothing to export, nothing to delete.

`Store.Boot.verify_table_shapes/0` runs after migrations and refuses to finish
booting on a disagreement (`{:schema_shape_mismatch, table, expected, actual}`),
which catches the other cause: an attribute added to `Schema` with no migration
written to carry existing tables to it. If a restart aborts with that, the fix is
a migration, not a reset.

### Recording a PR the run didn't record

A `:done` feature whose drawer shows **"No PR recorded"** either had its
publish fail, or was built before `pr_url` was persisted at all. The publish
step is the only thing that writes that field automatically, so once the run
has moved on, an operator has to supply it:

```elixir
Autonomous.record_pr("001", "https://github.com/you/repo/pull/6")
Autonomous.record_pr("001", url, run_id: "r000001")   # an older run
```

The default targets the repository's **current in-flight** run; a completed or
parked run returns `{:error, :no_run}` and needs the explicit `run_id:`. The
call emits the same `[:speckit, :publish, :opened]` event the live path does,
so an open console updates the drawer immediately — no reload.

A publish that fails for a branch the orchestrator itself pushed no longer
needs this: `Worktree.push/2` prunes deleted remote branches and replaces its
own stale branch with `--force-with-lease`. It still refuses — loudly, as
`{:remote_branch_moved, branch, sha}` — when the remote branch moved outside
this repo, since that is someone else's commit.

---

## Run history & detail (018)

Every run for a repository is retained, successful or not — review any of them
without a live `Coordinator`, from `iex` or the console.

```elixir
{:ok, runs} = Autonomous.run_history()
Enum.map(runs, &{&1.run_id, &1.state, &1.outcome, &1.spend_usd})
# most recent first

Autonomous.run_history(outcome: [:halted, :escalated])
Autonomous.run_history(feature: "003")

{:ok, d} = Autonomous.run_detail("r000004")
f = Enum.find(d.features, & &1.feature_id == "003")
f.phase_attempts       # execution order, with outcome/model/cost/duration
f.escalations          # reason, originating phase, triggering evidence
f.remediation_attempts # each attempt, with the limit and threshold in force

{:ok, %{body: body}} = Autonomous.transcript(List.first(f.phase_attempts).transcript_ref)
```

In the console: `/runs` lists history (state badge, outcome, spend, per-feature
status chips, filters by outcome/feature); `/runs/:run_id` shows one run's full
detail — settings and amendments, per-feature phase attempts, escalations,
remediation attempts, and on-demand transcripts — plus **export** and
**resolve escalation** actions. The existing views (`/`, pipeline DAG,
escalations, transcripts) render the same store-sourced facts.

### Store capacity and pruning

The store has a capacity ceiling (`config :store_capacity_bytes`, default
1.5 GB) with headroom (`config :store_headroom_bytes`, default 150 MB).
Check it any time:

```elixir
iex> Autonomous.store_capacity()
%{status: :ok, used_bytes: _, capacity_bytes: 1_500_000_000, shortfall_bytes: nil, reclaimable_bytes: _}
```

A `run/1`/`resume/2`/`resume_run/1` refuses **before spending anything** when
headroom is gone:

```elixir
iex> Autonomous.run()
{:error, {:preflight, [{:store_capacity, %{shortfall_bytes: _, reclaimable_bytes: _}}]}}
```

Nothing else is affected by a capacity refusal — history, detail, transcript
retrieval, export, and prune all keep working, and any in-flight run is
untouched. Hitting the ceiling **mid-run** (not at preflight) is a write
failure, not a refusal — it drains the same way persistence failure does
(above), discarding nothing.

**Pruning is the only mechanism that deletes recorded state**, and it's always
operator-initiated — preview first, confirm explicitly:

```elixir
{:ok, plan} = Autonomous.prune_preview(before: ~U[2026-06-01 00:00:00Z])
plan.removable          # what would go
plan.retained           # in-flight / resumable runs, each with a reason — never removed
plan.bytes_reclaimable

{:ok, res} = Autonomous.prune(before: ~U[2026-06-01 00:00:00Z], confirm: true)
```

A resumable run (in-flight, or with an open escalation/halt) is never removed
regardless of the boundary; `prune_preview/1` performs nothing on its own.

### Export

```elixir
{:ok, path} = Autonomous.export_run("r000004", "/tmp/r000004.json")
```

One self-describing JSON file: every feature, phase attempt, escalation,
remediation attempt, setting, cost entry, and transcript, recoverable from
that file alone with zero external references (transcript bytes round-trip
byte-identically, including non-UTF-8 bodies via `"encoding": "base64"`).
Read-only — works mid-run and under a capacity refusal, and changes nothing in
the store.

### Dropped writes ("Data may be missing")

Mnesia keeps rows in memory and copies them to disk from a transaction log. If
it cannot read that log back it deletes it and carries on: memory still has the
writes, disk does not. Seen on a macOS host with `~/.autonomous` bind-mounted
into the container (`PREVIOUS.LOG` … `enoent`). `Store.LossMonitor` reports it as
a `store dropped committed writes` error in the log and an entry in the Mission
Control feed. The run keeps going, but **a restart before those rows are written
again loses them**, so do not restart the container; copy `store_dir` aside
first. A loss while the store boots is only in the container log.

A lost run-counter write no longer reuses a run id: `open_run/2` takes the higher
of the counter and the newest recorded run. Before this, the next wave took over
the finished run's record, and the console showed the old wave's progress on the
new wave's features.

### Node-name failure mode

The store is a single-node Mnesia schema, keyed to the node name that created
it. Starting the orchestrator under a **different** node name than the one
that created the schema is a **hard failure that names both names**, not a
silent new (empty-looking) store:

```elixir
{:error, {:schema_node_mismatch, expected: node(), schema: [...]}}
```

The app does not boot. This is deliberate (Constitution Principle II) — a
foreign schema silently presenting as "no history" would be exactly the kind
of silent data loss the store exists to prevent. If you see this, you're
running with a different `--name`/`--sname` (or none) than whichever process
created `store_dir`; start with the same node name, or — only if you're
certain the old store is truly abandoned — move `store_dir` aside by hand.

---

## Cost reporting

Cost is **informational** (039). There is no budget and no circuit breaker: a
run never stops, drains, or refuses to start because of spend. The `Ledger`
only accumulates each phase's cost for the run.

- **Where it shows.** The console topbar shows the run's spend as a plain USD
  figure; `Autonomous.print_status/0` prints a `spend:` line; the final report
  carries `spend`, and the closed run record stores it (`spend_usd`), which Run
  History and Run Detail show.
- **Reported, from tokens, estimate (065).** A phase's cost is, in order: the figure the
  provider reported (kind `:actual`, label `reported`); else token counts × the model's price in
  `config :autonomous, :model_prices` (`:tokens`, `from tokens`); else the per-phase estimate in
  `cost_estimates` (`:estimate`, `estimate`). `Cost.for_phase/3` returns `{amount, kind}`.
  Prices are keyed by the **full** model id; an alias (`opus`, `sonnet`) resolves through
  `ANTHROPIC_DEFAULT_<ALIAS>_MODEL`, and with that unset there is no price and the figure is an
  estimate. A model without all four price classes is never partly priced. claude-agent-acp
  0.70.0 reports a cost but no per-class tokens, so today a non-reported figure is an estimate.
  A session that failed to start costs `0.0` and is labelled `estimate`. The implement roll-up
  carries the weakest kind of its chunks. The final report's `spend:` line lists the estimated
  and from-tokens shares when there are any; Run Detail marks the attempt's cost cell
  (`data-cost-kind`) and appends `(estimate)` / `(from tokens)`; the export writes the kind name;
  `init`'s `result.json` `cost_source` is the weakest of its sessions. Treat the figure as
  approximate when it is not `reported`.
- **Resume.** `resume_run/1` restores the run's recorded spend before releasing
  anything, so the figure stays cumulative across a crash.
- **Legacy records.** Runs recorded before 039 may carry a
  `{:needs_human, :breaker}` reason (rendered "breaker tripped while awaiting
  answers"), a clarify round ended by `breaker`, or a `budget_usd` setting; they
  still load and render.

---

## When a feature fails

`:failed` means a phase errored, the runner crashed/timed out, or the worktree
couldn't be created (missing scaffold — run `TargetPreflight.verify/1`). The worktree
is kept and its generated artifacts are committed to the branch. Inspect the
feature's phase attempts and transcripts via `run_detail/1`/`transcript/1` (or
the console's `/runs/:run_id`), fix the cause, and re-run (`resolve/1` first
if a worktree/branch is in the way).

Common `:failed` / no-output causes seen in practice:
- **A session hit its deadline.** Every harness session (a phase, or one
  implement chunk) runs under a wall-clock deadline enforced *inside* the
  action by `PhaseSession`: `config :phase_timeout` (default 50 min) for a
  phase; for an implement chunk `max(phase_timeout,
  implement_chunk_timeout_per_task × tasks in the chunk)` (default 4 min/task,
  so a 23-task task-phase gets ~92 min). On expiry the CLI subprocess is shut
  down cleanly and the session folds to `error: {:deadline_exceeded, ms}` —
  for a chunk that counts as exhaustion (progress so far stands, the same
  task-phase is re-dispatched or judged stuck), for any other phase the
  feature fails with that reason. Each chunk session is its own
  `implement_chunk` row in the run's phase attempts, so the one that ran out
  of time is visible by name. `config :jido_action` guards are deliberately
  off (`default_timeout: 0, default_max_retries: 0`) — the library timeout
  orphaned the CLI and silently re-ran the whole phase; see the comment in
  `config/config.exs`. If a dense task-phase legitimately needs longer,
  raise `implement_chunk_timeout_per_task`.
- **A phase refused and asked a question.** See the artifact gate below.

---

## Artifact & converge gates (no-op phase detection)

A phase can return a *perfectly successful* transcript while writing **nothing**:
it refused, asked a clarifying question no one can answer headlessly, or no-opped
because an upstream artifact was missing. Without a filesystem check the pipeline
marches on and opens a PR for an unbuilt feature — every downstream phase
reporting the problem in prose that nobody reads.

Three deterministic gates close this:

| Gate | Check | Terminal |
|------|-------|----------|
| artifact | after `plan` → this feature's `plan.md` exists **and is not the unfilled template**; after `tasks` → `tasks.md`, same; after `implement` → the worktree has changes **outside** `specs/`, `.specify/`, and the log dirs | `:failed`, reason `{:missing_artifact, phase, what}` |
| incomplete session | the session reported success while tool calls it made never returned — it ended its turn mid-flight | `:failed`, reason `{:incomplete_session, phase}` |
| converge | converge's last line is `## CONVERGE: NOT READY` | `:failed`, reason `:converge_not_ready` |

All three keep the worktree for post-mortem.

**`plan.md (unfilled template)` — plan wrote only the scaffolding.** Spec Kit's
`setup-plan.sh` copies `plan-template.md` into `specs/<feature>/plan.md` *before*
the model writes anything, so an existence check alone cannot tell real output
from an untouched template. The artifact gate therefore also reads the file, and
reports `plan.md (unfilled template)` when it still carries the template's own
markers (an identical copy, `ACTION REQUIRED` comment blocks, `[FEATURE]` /
`[###-feature-name]` / `[DATE]` placeholders, a bracketed **Structure Decision**,
or a Constitution Check with every box unticked). Two independent markers must
agree before it fires, so a real plan that leaves one stray placeholder still
passes.

The usual cause is a plan session that dispatched research subagents and then
ended its turn: headless, ending the turn ends the session, and nothing collects
the subagents afterwards. That is also what the incomplete-session gate detects
directly. Both outcomes are retried once (`config :autonomous, phase_max_retries:`, default 1)
before the feature fails, because a fresh session is the most likely fix and
neither reproduces deterministically. A *plainly* missing `plan.md` is not
retried — see the `plan_stack` note below.

To resume such a feature, reset the artifact first: the checkpoint commit holds
only the template, and `setup-plan.sh` skips its copy when the file already
exists, so a resume that leaves it in place hands the model a populated-looking
document. Drop the commit (`git reset --hard <the checkpoint before plan>`) in
the worktree, then `continue_run(from: :plan, prompt: "...")` — a plain
`rm plan.md` is undone by the resume, which calls `git reset --hard HEAD`. `analyze` also escalates on a `high`
finding now (`:escalated`, reason `:high_findings`); `critical` still halts.

**The most common trigger — a contradictory `plan_stack`.** If the stack handed
to `plan` conflicts with the target's own constitution/manifest (e.g. a Python
stack against a Phoenix repo), plan will refuse and ask which to use, then write
no `plan.md`. Leave `run.plan_stack` **undeclared** so plan derives the stack from
the target itself; set it only for a target whose spec deliberately leaves the
stack open:

```toml
[run]
plan_stack = ["Python 3 (standard library only: argparse, unittest)"]
```

Read the feature's `plan` transcript (`transcript/1`, or `/runs/:run_id` in the
console) to see exactly what plan said.

---

## Session died at startup or ended without a result (034)

**Symptom.** A feature fails within seconds with
`<phase> session failed to start: <excerpt>` or
`<phase> session ended without a result: <excerpt>` (task-phase and remediation
variants name the chunk or attempt) instead of hanging to the phase deadline.

**Cause.** The `claude` CLI exited before or during the session; the excerpt is
its `stderr` (bounded to 2,000 characters). The usual trigger is an unreadable
`~/.claude.json` (torn by a host write), a bad login, or a crashed CLI. The
orchestrator retries once (not while a supersession drain is requested), then fails
with `{:session_died, phase, detail}`. A start failure costs $0.

**Fix.**

1. Read the excerpt in Run Detail or the transcript.
2. In a `--with-login` container, restart it to re-seed `~/.claude.json` from the
   host (see `docs/container.md`).
3. Re-run with `Autonomous.resume/2`.

## Session cut at its deadline (071)

**Symptom.** A feature fails with a reason such as
`test deadline exceeded after 50 min (last command still running for 40 min: npx playwright test --project=chromium && …)`
instead of the old `test: error` / `task-phase N "title" made no progress in L consecutive sessions`.

**What it means.** The orchestrator cut the session at its wall clock (`Config.phase_timeout/0`, or the
per-chunk deadline). The sentence names the phase (or task-phase / remediation attempt), the budget in
whole minutes (`<1 min` below one), and, when a tool call had not returned, how long the most recently
started one had been running and its command (first line, at most 120 characters, then `…`). With no
open call it ends after the budget. A task-phase that hit its no-progress limit on a cut session adds
`; no progress in L consecutive sessions`.

**Where it shows.** The run report, Run Detail (feature reason, run stopped reason), Mission Control's
parked banner, the Runs list and Escalations. The conversation status line (`/live`, Transcripts) shows
`deadline exceeded · last command still running for M min: <command>`, derived from the `end` entry alone.

**Reading the conversation file.**

- `tool_input` entries carry a call's merged input (a call's input often arrives on later updates, so
  the first `tool_call` has none). They add no row of their own; they fill the call block and its
  `Tool(summary)`. Text is masked like every entry.
- The `end` entry has `running`, present only when a call had no result at the end: `call_id`, `name`,
  `input`, `started_at`, ordered by `started_at`. Its last item is the command the session was in.
- Files written before 071 have neither and render as before (`deadline exceeded`, no command).

**`{:deadline_exceeded, where, d}` records.** `d` is `%{deadline_ms, running, optional no_progress}`;
`running` is `nil` or `%{name, command, running_ms}`. The term lands where `{phase, :error}`,
`{:stuck_task_phase, …}` or `:remediation_failed` used to; records written earlier keep their old term.

**Unchanged.** Terminal status, retry (`PhaseStep`, `SessionRetry.once/2`), escalation, drain rules
(069) and shell timeouts. A session death or branch drift still takes precedence over a deadline.

**Prevention.** Every session prompt ends with a budget block (end time in UTC and minutes); the headless
note tells the model to write its report before a command that may take over a third of the time left, and
bug-fix `assess|fix|test` write a draft report early. A draft is never read as a pass. Whether a running
session can be told its time is running out is recorded in `docs/harness-contract.md` (Q6, Q7): a command is
visible at permission time except for read-only ones; `Session.steer/3` is accepted but the model ignores it.

## Implement sweeps stall after a command moves to the background (032)

**Symptom.** An implement chunk or sweep ends "successfully" with tasks
unfinished, or the feature fails with
`<where> ended waiting on backgrounded command: <cmd>`.

**Cause.** The CLI caps a foreground Bash call (built-in 10 min) and moves a
longer command to the background. A headless session that then waits ends its
turn, which ends the session. The orchestrator now detects a backgrounded
command that was never read back, retries the phase once with a corrective
note, and then fails with `{:backgrounded_command, where, commands}`.

**Fix.**

1. Read the named command in the transcript. If it is a long verification gate,
   check the session's shell timeouts were derived from its deadline
   (`ShellTimeouts`, max = min(45, deadline − 5) min).
2. `Autonomous.resume/2` the failed feature.

---

## Spec numbers, wave collisions, and the empty-checkpoint net (022)

Wave numbering restarts at `001` for every wave, so a wave 2+ feature's `number`
is very likely already used by an earlier wave's finished feature in the same
target repository. Two independent fixes make that safe:

**Spec number allocation (FR-001–FR-003a).** Before a feature's first phase —
before its worktree even exists — the orchestrator allocates a repo-monotonic
`spec_number`: one past the highest conforming `specs/NNN-slug/` directory on
the base ref. That number, not `number`, composes the spec directory
(`specs/<spec_number>-<slug>/`) and the branch (`feature/<spec_number>-<slug>`).
`number` keeps every other job — store key, operator label, breakdown filename,
release ordering — so a resume, retry, or console lookup by wave number is
unaffected. A resumed/retried feature reuses its recorded `spec_number` with no
existence check; only a **fresh** allocation whose directory already exists is a
bug (the base moved, or numbering is damaged) and refuses loud, before any
worktree is created:

```
feature "001" failed: {:spec_number, {:spec_dir_exists, "specs/015-billing"}}
```

There is nothing to resume here in the usual sense — fix the base repository's
`specs/` numbering (or the stale directory) and re-run the feature fresh.

**Artifact resolution stays inside the feature's own directory.** A stacked
worktree carries every earlier feature's `specs/` directory as well as its own.
Every gate that reads a file (`SpecDir`) is constrained to *this* feature's own
`spec_number`/`id` — an ambiguous or cross-feature match resolves as "not
found", never another feature's file. If you see a feature apparently reading a
finished sibling's `plan.md`/`tasks.md`, that is the bug this closes; it should
not reproduce on a current build.

**The empty-checkpoint net (FR-012–FR-015).** Independent of both of the above:
a `specify`, `plan`, or `tasks` phase — the three phases whose contract is to
produce a named file — that reports success while leaving the working tree
**unchanged**, and whose artifact was **absent when the phase started**, fails
right there:

```
feature "001" failed: {:empty_checkpoint, :tasks}
```

This is deliberately distinct from `{:missing_artifact, phase, artifact}` (the
existing artifact gate, above) — both name "this phase produced nothing", but
`empty_checkpoint` is the one net that also covers `specify`, which has no
artifact-existence gate of its own. Neither net retries; the worktree is kept
for post-mortem exactly as any other `:failed` feature's is. A phase that
legitimately commits nothing — `clarify`/`analyze`/`implement`/`converge`, or a
`specify`/`plan`/`tasks` re-run over output that already existed (an ordinary
resume) — is never failed by this check.

## Untrusted workspace (036)

**Symptom.** The log shows
`untrusted workspace <path>: CLI ignored <kinds> from the committed pack; continuing`
(the log text still says "pack": it means the target's committed `.claude/` settings).
Since 039 this is a warning only — the phase is never failed for it.

**Cause.** The `claude` CLI ignored the committed `.claude/settings.json` because the
repo has no trust record. Containers get one automatically at startup (see
`docs/container.md`); on the host it is missing until you accept the trust dialog.

**Fix.**

1. On the host, run `claude` interactively once in the target repo and accept the trust
   dialog (one record covers all its worktrees). Later sessions pick it up.

A pre-039 record may show a feature failed with `{:untrusted_workspace, phase, obs}`;
it still renders (`untrusted_workspace in <phase> — … Trust it, then resume/2.`) and
`Autonomous.resume/2` from that phase works as before.

## Tests not run: missing system package (037, 063)

**Symptom.** An implement/converge summary says tests could not be built or run because an
OS package is missing (`pkg-config`, `libasound2-dev`, a `-dev` header…), or a feature is
escalated with `needs human — missing dependencies: <names>`.

Sessions cannot install anything (feature 063; agent root and `--agent-root` are retired,
`scripts/autonomous` exits 2 on the flag). A session that lacks a dependency stops and writes
`## NEEDS HUMAN` in **this feature's** `spec.md`, one bullet per dependency; the orchestrator
escalates the feature and parks a backlog run. It never edits `spec.md`.

**Fix.**

1. Declare the dependency in the target's `.autonomous.toml`: `image.apt` for OS packages,
   `image.setup` or `image.manager` for toolchains. Merge that change to the base the run
   builds from. (`build --apt` is retired, feature 064; a package most targets need belongs in
   `scripts/apt/base-packages`.)
2. Restart the instance (`scripts/autonomous stop`, then start again) so the image rebuilds.
3. `Autonomous.continue_run/1` or `Autonomous.resume/2` the feature. The resumed session checks
   each named dependency, deletes the `## NEEDS HUMAN` section when all are present, and
   continues; if one is still missing it leaves the section and the feature escalates again with
   the same names.

A pull request that changes `.autonomous.toml` or a declared manager file carries an
"Environment change" note: the change takes effect only after merge and a container restart.
See `docs/container.md` (System packages) and `docs/enforcement.md`.

## Missing dependency that names a declared capability (067)

**Symptom.** A feature is escalated with
`needs human — missing dependencies: playwright (declared capability: playwright → web)`, and
Escalations shows a `playwright → image.capabilities.web` line under the reason. The session named,
as missing, something the image was built with. The annotation is decided when the session stops
and saved with the reason; a later restart does not change it. The escalation itself behaves like
any 063 one (not retried, a backlog run parks, `spec.md` is not edited).

**Read it.** Check the image before changing anything: in `scripts/autonomous shell --target <repo>`,
look where the capability lives (`printenv PLAYWRIGHT_BROWSERS_PATH`, `printenv ANDROID_HOME`,
`command -v adb xvfb-run docker`). Read the bullet text in `spec.md` too.

- **The tool is there** (the usual case): resume, no file change.
  `Autonomous.resume("<id>", prompt: "<where the tool is>")`, or `continue_run/1` for a parked run.
  The session checks the advertised location, deletes the section and continues.
- **It is a real gap** (for example the project pins a Playwright version other than the declared
  one): pin the project's package to the declared version, or edit `.autonomous.toml`, restart the
  instance, then `continue_run/1`.

An escalation with no annotation names nothing the image declares: treat it as in the section above.

**Alias list.** A listed name is annotated only when it equals one of these (case ignored, one
trailing `@<version>` ignored; for `web` that version must equal the declared one) and the
capability is on:

| capability | names |
|------------|-------|
| `web` | `playwright`, `@playwright/test`, `playwright-core`, `playwright browsers`, `ms-playwright`, `chromium`, `chrome`, `google-chrome`, `firefox`, `webkit`, `browsers`, `playwright_browsers_path` |
| `desktop` | `xvfb`, `xvfb-run`, `x11`, `x server`, `virtual display`, `display`, `novnc`, `x11vnc`, `vnc`, `xdotool` |
| `android` | `android`, `android sdk`, `android-sdk`, `android_home`, `android_sdk_root`, `adb`, `emulator`, `android emulator`, `sdkmanager`, `avdmanager`, `platform-tools`, `cmdline-tools` |
| `docker` | `docker`, `docker compose`, `docker-compose`, `compose`, `docker buildx`, `buildx`, `docker engine`, `container engine`, `dockerd`, `docker_host` |

Project packages (`node_modules`, `deps`, a virtualenv) are never a missing dependency: sessions
install them into the worktree from the committed manifest and lockfile.

## Console shows "live status delayed" (038)

Mission Control shows `live status delayed — Coordinator.status/1 not answering;
showing last known state` when the console's refresh of the run controller has
been missed **twice in a row**. A single missed refresh shows nothing.

- The console keeps the last good status and the telemetry feed; nothing is
  cleared and no page crashes. The notice clears itself on the first refresh
  that succeeds.
- The log carries one `warning` per stall (re-logged at most once a minute while
  it lasts) and one `info` line on recovery — never an `error`.
- If it persists, the run controller itself is stuck: check `Autonomous.status/0`
  and the run's session deadlines (see "When a feature fails").
- `ConsoleProjection` rebuilds its feed (newest 200) and feature slices from the
  durable record of the in-flight, else parked, run on every start, so a restart
  keeps history. What is **not** recovered: live-only messages with no durable
  record (e.g. chunk boundaries, remediation attempts, publish failures).

## Live and saved agent conversations (040)

Every agent session — phase, implement chunk, auto-remediation, remediation and
the PR describe session — is recorded as it runs.

- **Live.** Mission Control shows the live session below the running feature
  (and a `live session` pill on its row; Run Detail has the same pill); `/live`
  follows the newest in-flight session, `/live/:conversation_id` pins one.
  The `follow conversations` toggle follows the conversation: it keeps the
  view scrolled to the newest entry of the current session (scroll up to read
  and it waits until you are back at the bottom) and, when that session ends,
  moves on to the run's next session and keeps following it — on by default in
  Mission Control, off on `/live` (`/live?follow=1` turns it on); off, the view
  neither scrolls nor moves, stays on the end marker and offers a `next
  session` link. Joining late shows the
  most recent 500 entries then the live tail (reconnects resume without
  duplicates). At the end the view shows an end marker with the outcome.
- **Saved.** Transcripts (and the `conversation` column in Run Detail) open the
  full conversation of any ended attempt, 500 entries at a time. A retried phase
  lists `session 1` / `session 2`. A deadline-cut session ends with
  `deadline_exceeded` and its last tool call tagged `unfinished`.
- **Where the files live.** `<transcript_root>/conversations/<run_id>/<feature_id>/<conversation_id>.jsonl`
  under the machine-global transcript root (survives container rebuilds; never
  inside a target repo). Directories are `0700`, files `0600`. Mnesia records
  only a reference (status, reason, entry count, bytes); the pruner deletes the
  files of the attempts it prunes.
- **Masking.** Exact values of `CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_API_KEY`,
  `ANTHROPIC_AUTH_TOKEN`, `GH_TOKEN` and `GITHUB_TOKEN` (8+ chars) are replaced
  by `[masked:NAME]` before anything is broadcast or written. Other secrets are
  not detected.
- **Capture status.** `captured` = complete; `partial` = rows then
  `ended without an end marker — <reason>` (`recorder_down`, `close_timeout`,
  `{write_failed, posix}`); `not_captured` = the final text transcript is shown
  under `No full conversation captured: <reason>` (`{open_failed, posix}`).
  Capture never changes a session's outcome or duration. Attempts recorded
  before 040 show `No full conversation was recorded for this attempt`; a
  missing or unreadable file shows `Saved conversation missing at <path>` plus
  the final text.
- Export carries status/reason/entry count/bytes per attempt only — no path, no
  content.

### Reading a conversation: blocks, status line, frames (042)

The live and saved views classify what a session records instead of listing every frame.

- **Scroll.** Prompt/context, thinking and tool calls are folded to one line (`Bash(ls -la)`);
  a tool result nests under its call with its first 5 lines and `+N lines` to expand. Task,
  retry, failed-hook and failed-result entries are one-line markers.
- **Status line** (sticky bottom; Mission Control, `/live`, Transcripts): activity, turns,
  tools, background tasks, elapsed, rate limit, cost/duration. Live it ticks once a second;
  saved it is static and equals the live end state. When the session's file cannot be read
  at join time the counters are seeded from the last 500 entries and shown as `≥ n`.
- **`show all frames`** (`?frames=all`, combines with `follow=1`; no URL in the embedded
  panel) restores every recorded entry as a folded `<kind> · <sub-kind>` row.
- **Header** adds model alias · resolved model · `cli <version>` once the session's `init`
  arrives; nothing is shown for a value that is not known.
- Re-measure on your own transcripts: `AUTONOMOUS_CENSUS_DIR=<dir> mise exec -- mix test --only census test/autonomous/web/census_test.exs`.

### Errors, stderr, tokens, attribution (043)

- **Failed sessions read as failed.** An SDK-synthetic or error result is stored with
  `is_error: true` and its text; the marker reads `result · error_during_execution — <reason>`
  (`no reason given` when the CLI sent none) and the status-line chip turns `done` → `failed`
  (`<outcome> · result error`). A genuine success is unchanged.
- **CLI stderr** is recorded in arrival order as quiet `stderr` rows (consecutive identical
  lines collapse to `×N`; not hidden by `frames`). Capture is bounded: the first and last
  1,000 lines are kept, the middle becomes one `stderr · <n> lines dropped` row. Tune with
  `config :autonomous, :conversation_stderr_head` / `:conversation_stderr_tail` (positive
  integers; anything else raises at read). Credential values are masked like all other text.
- **Tokens.** The status line shows `in 12.1k · out 3.1k` from streamed per-message usage
  (cache tokens excluded; `≥` when only the window is known), after turns and before cost.
  Cost still appears only once the result reports it. Files without usage show no figure.
- **Attribution.** Entries from subagent frames store `parent_tool_use_id`; views are unchanged.
- **File format v2.** New files carry header `version: 2`; v1 files still open and render
  identically; a version above 2 is refused by name (`{:unsupported_version, v}`).

## Persistent volumes for a target (041)

Use when a target re-downloads toolchains or rebuilds from scratch every restart
(incident `r000003`). Reference: `docs/container.md` "User-defined volumes".

1. Add one `[[volume]]` per cache to the target's `.autonomous.toml` (see the worked examples in
   `docs/container.md`) and commit it. Migrating from the retired host `volumes.toml`: move its entries
   unchanged and delete the host file; while it exists, a start exits 2 naming it. `volumes --init`
   is retired (exit 2).
2. `scripts/autonomous volumes --target ../repo` — dry check: entries, `absent`/`present`,
   `declaration valid (N volumes)` or every violation (exit 2). `volumes` and `reset-cache` read only
   the `[[volume]]` table.
3. Start as usual (`console`/`shell`/`release`). The start prints `autonomous: volumes <file>`,
   one line per volume and a notice per overridden image variable. A bad declaration starts
   nothing (exit 2, `nothing was started; fix .autonomous.toml and retry`).
4. Configuration (`/config`) shows the "declared volumes" group *as applied at start* with
   space used (measured in the background; `unknown (reason)`, never `0`, when it cannot be
   measured). Editing `[[volume]]` in `.autonomous.toml` needs a restart to take effect (the image is not rebuilt).
5. Verify persistence: write under a declared variable's path, `stop`, start, the data is
   there; `git status` in the worktree/target shows no new build output.
6. Reset: `stop`, then `reset-cache --target ../repo [--volume name]...` (exit 75 while the
   instance runs; idempotent). `stop --purge` removes every declared volume of the target.
   A volume removed from the declaration stays until `docker volume rm <name>` (listed by
   `volumes` as `kept, not declared`).

Three-target walkthrough (Rust `mod-player`, Node+pnpm `fretboard-master`, Elixir
`autonomous`), rejection table and smoke: `specs/041-user-defined-volumes/quickstart.md`,
`scripts/container-smoke.sh volumes`.

## Mission Control layout (045)

- **Telemetry feed hide/show.** The feed column has a *hide* control; hidden, the main panel takes the full width and a *show telemetry* button sits beside the status strip. Events keep accumulating while hidden and reappear on show. The choice is per browser (`localStorage` key `autonomous.mc.telemetry`, via the `TelemetryPref` hook); storage unavailable ⇒ feed simply starts shown. The "live status delayed" line stays visible in both states.
- **Compact live panel.** The embedded panel on `/` shows the badge, header, status footer and an *open full view* button only; rows, follow and frames toggles live on `/live/<id>` (unchanged). The panel still auto-switches to the next session.
- **Backlog table.** Long slugs ellipsize (full slug in the `title`); the table scrolls inside its own container instead of sliding under the feed. The inline `live session` link in running rows is gone — use the panel button or Run Detail.
- See `specs/045-mission-control-polish/`.

## Container engine sidecar (046)

Declare `docker = true` under `[image.capabilities]` in the target's `.autonomous.toml` and start with
`scripts/autonomous console --target <repo>`; a missing `autonomous-engine:local` is built by the start.
**Retired (feature 064):** `build --docker` and `--docker` on a start are refused with exit 2 naming
`image.capabilities.docker`. Architecture and limits: `docs/container.md`.

**Refusals (nothing is left running).**

| Exit | Meaning | Do |
|---|---|---|
| 77 | Sidecar could not start; message names the cause (usually the host refused a privileged container) | Use Docker Engine on Linux or Docker Desktop with privileged containers allowed |
| 78 | Engine not ready within `AUTONOMOUS_ENGINE_TIMEOUT` (default 60 s), at the wrapper or the entrypoint probe | Read the last engine log lines in the message; check host disk; `reset-cache --target <repo> --engine` if storage is corrupt; raise the bound on a cold host |
| 5 | The agent image has no docker client, or a published engine image is missing | Declare `image.capabilities.docker = true` in `.autonomous.toml` and restart (the target image is rebuilt) |
| 3 | Compose older than 2.24.4 | Upgrade Compose |

**Cleanup residue.** At each phase boundary the orchestrator removes all containers,
networks and volumes from the engine (never images). If that fails or times out it logs a
residue line naming what remained and the phase outcome is unchanged. Remove leftovers by
hand from `shell` (`docker rm -f $(docker ps -aq)`, `docker network prune -f`,
`docker volume prune -f`) or restart the instance (the entrypoint sweeps on start).

**Storage.** Pulled images persist across `stop`. `stop --purge` removes them with the
declared volumes; `reset-cache --engine` removes only the engine storage (refused with 75
while the instance is up).

**Configuration row "container engine"** (shown only when the engine sidecar was requested through `docker = true`):
`checking…` while probing; `available — engine <version>`; `unreachable — <cause>` (reload
to re-probe; the engine container may have stopped). No row without `docker = true`.

See `specs/046-docker-sidecar/`.

## Target image build (053)

**Reading the start output.** `autonomous: image <tag> reused` means the inputs are unchanged: no
build, no step lines. `building (changed: …)` names what differs from the segment's newest other
image (`base`, `packages`, `manager files`, `setup`, `capabilities`, `image recipe`); `(first image of this segment)`
means there is none. `waiting for another start of this target to build its image` means another
start holds the segment lock; after it finishes this one reuses the image and, for console/release,
is refused with 75 because that start is now serving the target.

**After upgrading to 073.** Each target shows `building (changed: image recipe)` once, then `reused`.
A manager's `env` and `path` now apply to its own `install` and `run`, so a workaround that spells out
the binary's full path and inline variables in `run` may be removed (it also still works).

**A failed build (exit 84).** The block names the step (`setup: make bootstrap`, `mise: mise install`,
`packages: …`, `permissions: <entry>: <file>`, `agent CLI check`), prints the last 40 lines and the
log path `~/.autonomous/target-images/<segment>/build.log` (the previous build's log is replaced).
Nothing was started and no image was removed. Fix `.autonomous.toml` (or the manager file it copies),
commit, start again. `permissions:` means a file a manager installed on its `path` is not executable
by an arbitrary non-root UID; `agent CLI check` means the build broke `/usr/bin/claude`.

**Purging.** Old images are removed automatically after a successful build, except one a container
uses. `scripts/autonomous stop --target <repo> --purge` removes every target image of the segment
(and the volumes it already removed). If automatic cleanup warns `could not remove <ref>`, stop the
container that uses it, then `stop --purge`.

## Capabilities in the target image (055)

**Reading the start output.** `step     capability: web (playwright 1.49.1)` lines appear before `packages:`
when `[image.capabilities]` turns something on. `building (changed: capabilities)` means a declaration or a
recipe in use changed; editing the recipe of a capability that is off changes nothing (`reused`).

**Refusals.** `--viewer` without `desktop = true` exits 2 with
`--viewer needs image.capabilities.desktop = true in .autonomous.toml`. A `web.playwright` that is not an
exact `MAJOR.MINOR.PATCH` (`^1.49`, `latest`, `1.50.0-beta.1`) or an unknown key under
`[image.capabilities]` exits 2 with every violation and `nothing was started`. A manager or volume `env`
entry that names a variable a capability sets (`PLAYWRIGHT_BROWSERS_PATH`, `NODE_PATH`, `ANDROID_HOME`, …)
exits 2: drop it or turn the capability off.

**A failed recipe (exit 84).** The block names `capability: <name>`; for `web` the version is in the label,
so a `404` from `npm` means a version that does not exist. `docker = true` with no local engine image builds
`autonomous-engine:local` first (`image    autonomous-engine:local building`); a failure there names
`engine image`. A published start pulls the published engine image instead.

**Android.** `android = true` needs a usable `/dev/kvm` for the emulator; without one the start prints the
same warning and continues without the device. Configuration shows the capabilities in the
"declared environment" group (`capabilities` row).

**Retired build flags (064).** `--web`, `--desktop`, `--android`, `--docker` and `--apt` are refused on
`build`, `shell`, `console` and `release` with exit 2, naming `image.capabilities.<name>` or `image.apt`
(`PLAYWRIGHT_VERSION` is refused by `build` the same way); nothing is started. The base images
(`autonomous-dev:local`, `autonomous-release:local`) carry no capability or extra package.
To move a capability off a retired flag, declare it in the target's `.autonomous.toml` and restart.
See `specs/064-retire-build-flags/`.

## Private package registries (060)

Declare a registry in `.autonomous.toml` (`[[registry]]`: `name`, `ecosystem`, `url`, optional `scope`);
the secret never goes in the file. The token comes from the host env variable
`AUTONOMOUS_REGISTRY_TOKEN_<NAME>`, where `<NAME>` is the registry `name` upper-cased with every
non-alphanumeric character turned into `_` (`internal-npm` ⇒ `AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM`).

- **Exit 85** (before any container, network, volume or pull): a declared registry's variable is unset,
  empty or shorter than 8 characters. The message names the variable and registry, never a value.
  Export the variable in the shell that runs `scripts/autonomous` and start again.
- **Exit 84, `registry token check`**: the build finished but a token was found in an image layer; the
  image is removed. A manager `run`/`setup` step must *reference* the variable
  (`$AUTONOMOUS_REGISTRY_TOKEN_X`), never write its value into a file the image keeps (`.npmrc`,
  `pip.conf`, a copied settings file). Delete the file in the same step, or pass the token per command.
- **Build and sessions.** The token reaches build steps as a build secret (exported only for that step's
  process); build output and the saved log are masked (`[masked:<VARIABLE>]`). Agent sessions inherit the
  variable so `npm install` and similar work; conversation files, the store and the console mask it.
  The engine sidecar never receives it. Configuration shows each registry's name, ecosystem and URL only.
- **Reuse.** `[[registry]]` is not an image input: editing a URL or scope reuses the image.
- **Known limit.** A token a session writes into a worktree file is committed and pushed undetected;
  this slice has no pre-push scan.

## CI fixture target image (056)

**Reading a failure.** The `images` job fails in one of three places. `Validate fixture target file`: the
fixture `.autonomous.toml` has violations (listed by the validator); nothing was built. `Fixture target image
- build`: a step failed (`FAIL build fixture`, step name and last 40 lines; `capability: web` points at a
recipe or a base package it needs). `Runtime check fixture - <check>`: the image built but a tool is missing
(`manager`: not on the session `PATH` / not executable; `package`: not installed; `docker`: names the failing
component). `Runtime check fixture - stop` always runs and removes the container, the run's target images and
the state. Android is not covered in CI; use `scripts/container-smoke.sh capabilities`.

## Declared environment in the console (054)

Configuration shows what the container was built from: image tag, `apt` packages, managers (files,
`PATH` dirs, masked variables) and the setup step count, as of this start. `declared environment
unavailable: <reason>` means the instance was not started through `scripts/autonomous`, or the delivered
JSON is malformed or of an unknown version; the rest of the console is unaffected. The group never
follows later edits to `.autonomous.toml`: stop and start again to see them. Check from outside with
`scripts/autonomous rpc --target <repo> 'Autonomous.DeclaredEnvironment.current()'`.

## CI/CD pipeline and image releases (049)

**What runs.** `.github/workflows/ci.yml` runs four checks on every pull request to `main`
and every push to `main` or a `vX.Y.Z` tag, all on the toolchain pinned in `mise.toml`:
`compile` (`mix compile --warnings-as-errors`), `format` (`mix format --check-formatted`),
`test` (`mix test`, default suite only: no `--include`, no paid or live runs) and `images`
(builds the dev, release and engine images from `docker-bake.hcl` with UID/GID 1000, then
runs the headless runtime check `scripts/ci/image-runtime-check.sh` on dev and release with
`--network none`; on the release image the `minimal` step checks that the minimal base carries no
browser, display stack, Android SDK, container client, `sudo` or `mise` (057); finally it builds the
fixture target image from `test/fixtures/ci_target/` and checks it, see "CI fixture target image"). Since feature 050 the release image is checked twice: as 1000:1000 (`release`) and as a
different non-root identity (`release-any`, default `1003:1004`, override with
`AUTONOMOUS_CHECK_ANY_IDENTITY`), each with the extra `identity` (account lookups) and
`worktree` (git worktree add/commit/remove; files owned by the identity) steps.
`images` pushes nothing and uses no secret. A second push to the same
pull request cancels the running one; pushes to `main` and tags never cancel.

**Required checks (manual, once).** In *Settings → Branches → `main`*, require `compile`,
`format`, `test` and `images`.

**Cut a release.**

1. Bump `version:` in `mix.exs` and merge it to `main`.
2. Push the tag: `git tag vX.Y.Z && git push origin vX.Y.Z` (the tag must equal `mix.exs`;
   a mismatch fails the `publish` job before anything is built).
3. Read the job summary: published references and image sizes (for the release notes);
   it lists no variants.

**Tags.** `main` publishes `edge` and `sha-<12 hex>`; `vX.Y.Z` publishes `X.Y.Z`,
`sha-<12 hex>` and `latest`, for `ghcr.io/rzcastilho/autonomous-release` and
`autonomous-engine` only (the dev image is never published). `X.Y.Z` and `sha-…` are
immutable: the publisher refuses to overwrite one (`refused` in the summary, job fails;
bump the version instead). Re-running a job for the same commit keeps the existing
`sha-…` tag when its `org.opencontainers.image.revision` matches (`kept`). `edge` and
`latest` move; they are pushed only after every immutable tag succeeded.

**Retention.** `.github/workflows/retention.yml` runs daily (03:17 UTC) and deletes
package versions whose tags are *all* `sha-<12 hex>` and older than 30 days. Versions
carrying a release version, `edge` or `latest`, and untagged versions, are never deleted.
Manual run: *Actions → retention → Run workflow*; `dry_run` defaults to `true` and only
prints the report (deleted / protected / young / untagged). The scheduled run applies.

**Reading a failure.** Each job names its gate. `images` failures are one line per step and
kind, with the identity the container ran as (`FAIL entrypoint release-any (1003:1004): …`,
`FAIL minimal release (1000:1000): …`, `FAIL identity …`, `FAIL worktree …`, and on the
fixture image `FAIL browsers …`, `FAIL display …`, `FAIL viewer …`). A failure that appears only under `release-any` means a path
that is writable for UID 1000 only (home, `/app/tmp`, a root-owned file). The
entrypoint step also prints the container exit code and the last 30 log lines. A
dependency fetch failure in `compile`/`format`/`test` is retried once from a clean cache,
then names the unreachable dependency.

**Starting a published release as any user (050).** No local build is needed on a host
whose UID/GID is not 1000:

```bash
id -u; id -g                                   # e.g. 1003 and 1003
scripts/autonomous release --target ../ledgerlite --published edge
```

Files written to the target repo and the state root are owned by you. Exit 80 now has three
messages, all printed before anything is created:

- `published images do not run as root; this host is <uid>:<gid>. Start as a non-root user`
- `published image <ref> predates any-identity support and runs only as 1000:1000; this host
  is <uid>:<gid>. Select a newer reference or build locally: scripts/autonomous build --release`
  (also names the engine reference when the target declares `docker = true`)
- the pre-050 label mismatch (labels not 1000:1000) on a reference that lacks the identity label.

A `docker = true` start whose engine storage volume was written under another identity fails in
the sidecar log; clear it with `scripts/autonomous reset-cache --engine` or `stop --purge`.

**One-time manual settings.** Package visibility `private` for both packages; the
repository with the *Admin* role on both packages (the retention job deletes with
`GITHUB_TOKEN`); branch protection as above. Operators pulling an image need a
`docker login ghcr.io` with `read:packages` (see `docs/container.md`, *Published images*).

## Generate the first `.autonomous.toml` (061)

`shell|console|release` refuse a target without `.autonomous.toml` (exit 83). Write the first one with
an agent:

```bash
scripts/autonomous init --target <repo>        # needs python3 >= 3.11, flock, a built base image
```

`init` fetches the remote, forks the worktree `<state_root>/worktrees/<segment>/init` on branch
`autonomous-init` from `<remote>/<base>`, and runs one recorded agent session that reads the repository
and writes **only** `.autonomous.toml`. The host then runs three checks: (1) only that path changed,
(2) `target_file.py check` passes, (3) the target image builds (`target_image.py ensure`). A failing check
earns **one** retry: the first failing check's text goes back to the agent in a fresh session. Only when
all three pass does `init` commit exactly that one path, then (feature 062) push `autonomous-init` and open a
pull request against the base branch from a third, session-less container run. The body is built from the
committed file and the agent's closing message (one section per declared table, `no rationale given` when the
agent wrote none). It never touches your checkout, its branch or its base, and never force-pushes.

| Exit | Meaning |
|-----:|---------|
| 0 | committed on `autonomous-init`, pushed, pull request opened (URL printed) |
| 86 | the checkout or `<remote>/<base>` already has `.autonomous.toml` (`init` writes only a first file) |
| 87 | another `init` runs, or a leftover `autonomous-init` branch/worktree exists; names both |
| 88 | no remote, the remote cannot be fetched, it has no base branch, or the pull-request/branch lookup failed; names the remote |
| 89 | no proven file: session failed, a check failed twice, the commit failed, or interrupt; worktree kept |
| 90 | no publishing credential (SSH agent/`gh` login/`GH_TOKEN`); nothing was created |
| 91 | file proven and committed, publishing failed (push rejected, `gh pr create` failed, body failed, interrupt); branch and worktree kept |
| 92 | an open pull request from `autonomous-init` already exists; its URL is printed |
| 93 | the chosen harness (`--harness`, default `claude`) has no usable credentials or is not installed; nothing was created |
| 2, 3, 4, 5 | usage, Compose not v2, `--target` not a git repository, image not built, as for every other command |

`init` accepts `--harness <name>` and `--model <m>` (feature 066): the harness that writes the file and its model
(default `claude` and that harness's `init` model, `opus`). Both are validated before any docker call (exit 2, one line
per violation, `target_file.py harness-check`); omitted, the run is byte-identical to 062.

Refusals (86-88, 90, 92, 93) happen before any branch, worktree, image or session exists, and the run's state
directory is removed.

**Exit 91: hand-publish.** The commit is kept. The output lists the exact `git push` / `gh pr create`
commands (`--fill` when no `pr-body.md` was written). Run them yourself, or clean up and retry.

**Re-run.** An open pull request from `autonomous-init` ⇒ 92 (review or close it). A remote
`autonomous-init` branch left after its pull request was closed unmerged ⇒ 87 naming
`<remote>/autonomous-init` and the delete command:

```bash
git -C <repo> push <remote> --delete autonomous-init
```

**Reading what the agent did.** Every attempt's conversation is recorded (masked, mode `0600`) and the
final block lists each path in start order, on success and on 89. The agent's closing message has one
`## <section>` per table with the repository files that justify it. `result.json` and the attempt files
sit in `<state_root>/init/<segment>/<stamp>/`. Cost is informational (`reported` or `estimate`).

**Clean up a leftover (after 89 or a rejected branch).**

```bash
git -C <repo> worktree remove <state_root>/worktrees/<segment>/init
git -C <repo> branch -D autonomous-init
scripts/autonomous stop --target <repo> --purge      # also removes the segment's target images
```

`init` starts no run: no run record, feature or store write exists afterwards. See `docs/container.md`,
`specs/061-init-generates-target-file/`, `specs/062-init-opens-pull-request/`.

## Helper scripts

**Reset a target's orchestrator state.** `scripts/reset-target.sh <target-repo>` lists the target's
worktrees and transcripts under `~/.autonomous/{worktrees,transcripts}/<segment>/`; add `--yes` to
delete them. It never touches `feature/NNN-slug` branches or anything inside the target repo.

**Container smoke checks** (run by hand, not in the suite): `scripts/container-smoke.sh <hook>`.

| Hook | Checks |
|---|---|
| `us1` | the orchestrator runs only inside its container |
| `us2` | run state survives container restarts and recreation |
| `us3` | the web console |
| `us4` | the self-contained release image (also a published reference) |
| `us5` | web and desktop capabilities |
| `us6` | Android capability |
| `secrets` | image layers, the saved image and tracked files hold no operator secret |
| `trust` | the container trusts exactly the repo and the worktree root (036) |
| `sysdeps` | base system packages and no `sudo` (037, 063) |
| `conversation` | credential values are masked, conversation files are owner-only (040) |
| `volumes` | `[[volume]]` declarations (041, 058) |
| `engine` | the container engine sidecar (046) |
| `publish-auth` | SSH agent and `gh` login forwarding (048) |
| `published-identity` | a published image under a non-1000 UID/GID (050; takes a published ref) |
| `target-image` | the target image build (053) |
| `capabilities` | `[image.capabilities]` (055) |
| `retired-flags` | the retired build flags are refused (064) |
| `run-defaults` | `[run]` defaults (059) |
| `registries` | `[[registry]]` tokens (060) |
| `init`, `init-pr` | `init` without and with the pull request (061, 062; `init-pr` needs `SMOKE_AGENT=1` and `AUTONOMOUS_INIT_PR_SMOKE_REPO`) |
| `all` (default) | `us1`–`us6`, `secrets`, `trust`, `sysdeps`, `conversation`, `volumes`, `engine`, `publish-auth`, `retired-flags` |

## Session environment isolation (068)

If a target's build behaves differently inside an agent session than in its own shell (wrong Mix
environment, release-script variables), check the session's launch environment: since 068 it omits
`MIX_ENV`, `MIX_ARCHIVES`, `PHX_SERVER`, `ROOTDIR`, `BINDIR`, `EMU`, `PROGNAME` and every `RELEASE_*` variable. To give a session one of them, declare it in `.autonomous.toml` (manager `env` or `[[volume]]`
`env`; `RELEASE_*` and `PHX_SERVER` remain reserved and are refused by `target_file.py check`). Follow-up
not covered: `AUTONOMOUS_*` and toolchain-default variables. See `docs/container.md`.
