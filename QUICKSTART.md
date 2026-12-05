# Quickstart

From zero to a first autonomous run. Every command below is copied from
`scripts/autonomous` or `docs/runbook.md`; see those for the details.

## What you get

The orchestrator takes a backlog of feature files in a **target** repository,
runs the Spec Kit loop (`specify → clarify → plan → tasks → analyze →
implement → converge`) for one feature at a time inside a container, and opens
a stacked pull request per finished feature. You watch and unblock it from
`iex` or the web console.

## 1. Prerequisites

- Linux with Docker Engine and Docker Compose v2 (`docker compose version`).
  Compose ≥ 2.24.4 if the target declares `docker = true`.
- `python3` ≥ 3.11 and `flock` on the host (every start validates `.autonomous.toml`).
- `git`, a running SSH agent holding a key with push rights (`ssh-add -l`), and a host `gh auth login` (config file, not keyring-only). `GH_TOKEN` is only a fallback.
- An Anthropic credential: `ANTHROPIC_API_KEY`, `CLAUDE_CODE_OAUTH_TOKEN`, or a
  host `claude` login (used through `--with-login`).
- `uv` to install the `specify` CLI for the target bootstrap (step 4).
- `~/.autonomous` on a local disk (not NFS/SMB/FUSE).

## 2. Clone and set credentials

```bash
git clone git@github.com:rzcastilho/autonomous.git
cd autonomous
cp .env.example .env
```

Fill in `.env`:

```dotenv
ANTHROPIC_API_KEY=            # or CLAUDE_CODE_OAUTH_TOKEN, or leave both empty and use --with-login
# GH_TOKEN= is optional: fallback when there is no agent or the gh login is keyring-only
GIT_AUTHOR_NAME=              # all four are required: a blank value makes git refuse every commit
GIT_AUTHOR_EMAIL=
GIT_COMMITTER_NAME=
GIT_COMMITTER_EMAIL=
ANTHROPIC_DEFAULT_OPUS_MODEL=claude-opus-4-8
ANTHROPIC_DEFAULT_SONNET_MODEL=claude-sonnet-5
```

Do not set `AUTONOMOUS_REPO` or `AUTONOMOUS_ROOT` (the wrapper sets them).
Never set `AUTONOMOUS_PR_WORKFLOW`, `AUTONOMOUS_MAX_CONCURRENCY`,
`AUTONOMOUS_BUDGET_USD`, `AUTONOMOUS_CONTAINMENT_PROFILE` or
`AUTONOMOUS_PLAN_STACK`: the app refuses to boot when they exist.

## 3. Build the image

```bash
scripts/autonomous build
```

Run it once, and again after `Dockerfile` or `mise.toml` changes. The one option is
`--release` (also build the self-contained release image). OS packages and capabilities
(`docker`, `web`, `desktop`, `android`) are declared per target in `.autonomous.toml`
(`image.apt`, `[image.capabilities]`); the `--apt`, `--docker`, `--web`, `--desktop` and
`--android` flags are retired (exit 2, feature 064).

## 4. Prepare the target repository (once)

The orchestrator drives a **separate** repository. Bootstrap it with Spec Kit,
write a real constitution, add the breakdown, commit, and make sure it has an
`origin` remote.

```bash
uv tool install specify-cli --from git+https://github.com/github/spec-kit.git@v1.4.2

cd /path/to/target-repo
specify init . --integration claude
```

This creates `.specify/` and `.claude/skills/`. Never run `specify init --force`
later inside a worktree.

**Constitution.** Replace `.specify/memory/constitution.md`: remove the
`AUTONOMOUS_TEMPLATE` marker and write checkable MUSTs (for example "monetary
amounts are integer cents; floating-point money is forbidden"). The `analyze`
gate can only enforce rules it can check.

**Breakdown.** Put one file per feature under
`specs/autonomous/breakdown/<package>/`, named `NNN-slug.md`. The number sets
the execution order; gaps are fine; numerically equal numbers are rejected at
load. A minimal file:

```markdown
# 001 — Core ledger (model, storage, add/list)

## Summary

Foundational expense model, local storage, and `add` / `list` commands.

## Acceptance

- Amounts stored as integer cents.
- `add` and `list` commands with tests.
```

A `## Prerequisites` section is allowed but is prose only; it does not change
the order. See `docs/breakdown-format.md`.

**Commit and push.** The orchestrator writes no file into the target or its
worktrees.

```bash
git add .specify .claude/skills specs
git commit -m "spec kit bootstrap"
git remote -v        # an origin remote is required
git push -u origin main
```

**Target file.** Every start reads `.autonomous.toml` from the target checkout
and exits `83` when it is absent. Let an agent write the first one:

```bash
scripts/autonomous init --target /path/to/target-repo
```

`init` reads the repository, writes only `.autonomous.toml`, proves that it
validates and that its image builds, then opens a pull request from the branch
`autonomous-init`. Review and merge the pull request, then pull the base branch
into your checkout. Exit codes 86–92 are listed in `docs/runbook.md`
(*Generate the first `.autonomous.toml`*).

The file declares the session environment (`[image]`: `apt`, `setup`,
`manager`, `[image.capabilities]`), persistent volumes (`[[volume]]`), private
package registries (`[[registry]]`) and run defaults (`[run]`). See
`docs/container.md`.

**Tech stack.** If the breakdown leaves the language or framework open, declare
it in the target file:

```toml
[run]
plan_stack = ["Python 3 (standard library only)"]
```

Leave it out when the target already has a manifest; a contradicting stack
makes `plan` refuse.

## 5. Start an instance

```bash
scripts/autonomous shell --target /path/to/target-repo
```

The wrapper prints the target, the instance node and the console address
(`http://127.0.0.1:<port>/`), then opens `iex` inside the container. Add
`--with-login` to reuse the host `claude` login, `--port <n>` to pin the console
port. Capabilities (including the engine sidecar, `docker = true`) come from `.autonomous.toml`.

Without an operator shell:

```bash
scripts/autonomous console --target /path/to/target-repo   # detached; prints the address when ready
scripts/autonomous port    --target /path/to/target-repo   # print the address again
```

One instance serves one target. A second instance for the same target exits
`75`.

### Run from a published image (optional)

CI publishes the release image. With `docker login ghcr.io` you can skip step 3 (any
non-root host UID/GID works):

```bash
scripts/autonomous release --target /path/to/target-repo --published edge   # or X.Y.Z | latest
```

It pulls, checks and starts the release; `port`, `viewer` and `stop` work as usual. See
`docs/container.md` (*Published images*) for the exit codes and what stays local-only.

## 6. Preflight and run

In the `iex` prompt:

```elixir
Autonomous.TargetPreflight.verify("/path/to/target-repo")   # => :ok
Autonomous.Telemetry.attach_default_logger()                # log phase transitions
{:ok, _coord} = Autonomous.run()
```

`verify/1` fails when the Spec Kit skills are missing, the template
constitution marker is present, the constitution is uncommitted, or the target
has no push remote.
`run/0` picks the only package under `specs/autonomous/breakdown/`; with
several packages pass `Autonomous.run(slug: "<package>")`.

To build **one** feature from a description, with no backlog file:

```elixir
{:ok, _coord} = Autonomous.run_spec("Add a health-check endpoint that returns service status and version.")
{:ok, _coord} = Autonomous.run_spec("Build the screen in the mockup", attachments: ["~/mock.png", "~/brief.pdf"])
```

Attachments are committed to the feature branch and pushed; never attach
secrets.

To start from a GitHub issue of the target repository, pass `issue: 42` (or
`"#42"`, or the issue URL) to `run_spec/2`.

You can also start either kind of run from the console's Trigger page.

## 7. Watch

```elixir
Autonomous.print_status()   # feature / status / elapsed, spend, run state
Autonomous.status()         # the same as a map
```

Console pages: `/` (Mission Control), `/live` (the agent conversation),
`/dag` (pipeline chain), `/runs` and `/runs/<run_id>`, `/transcripts`,
`/escalations`, `/trigger`, `/config`.

A feature ends `:done`, `:escalated`, `:halted` or `:failed` (`:never_started`
when the run ends first). Check the branch
before trusting `:done`:

```bash
git -C /path/to/target-repo log --oneline feature/001-core-ledger
```

## 8. Unblock

**Escalation** (`## NEEDS HUMAN` at `clarify`, or a High/Critical analyze
finding): read it in `/escalations`, write the decision under a `## Decisions`
section of the feature's breakdown file, commit it on `feature/NNN-slug` in the
kept worktree, then:

```elixir
Autonomous.resolve("001", decision: :continue)   # frees the worktree; the parked run re-runs it on its branch
```

**Missing dependency.** A session never installs tools by hand. When a tool is
missing, the feature escalates with `needs human — missing dependencies: <names>`.
Declare the dependency in `.autonomous.toml` (`image.apt`, `image.setup` or a
manager), restart the instance, then call `Autonomous.continue_run()`.

**Resume** a halted or escalated feature at its checkpointed phase, optionally
with guidance:

```elixir
Autonomous.resume("001", prompt: "Use integer cents everywhere.")
Autonomous.resume("001", from: :plan)
```

**Parked run.** A feature that ends anything but `:done` parks the run; nothing
else starts for that target until you decide:

```elixir
Autonomous.continue_run()   # re-run the stopping feature under the same run id
Autonomous.end_run()        # close the run; pending features become :never_started
```

**Interactive clarify** (opt-in, `interactive = true` under `[run.clarify]`): answer the
model's questions with `Autonomous.pending_questions/1` and
`Autonomous.answer/4` instead of escalating. See `docs/runbook.md`.

## 9. Stop

```elixir
System.stop()   # never Ctrl+C twice: a hard halt can lose the last store write
```

```bash
scripts/autonomous stop --target /path/to/target-repo           # containers only; state stays
scripts/autonomous stop --target /path/to/target-repo --purge   # also build volumes, declared volumes, engine storage, target images
```

Run state lives in `~/.autonomous/instances/<segment>/`; worktrees in
`~/.autonomous/worktrees/<segment>/`.

## 10. Troubleshooting

| Symptom | Meaning |
|---|---|
| wrapper exit `2` | usage error, a retired option (`--web`, `--desktop`, `--android`, `--docker`, `--apt`), `--agent-root`, `--with-login` without `~/.claude` + `~/.claude.json`, an invalid `.autonomous.toml`, a leftover host `volumes.toml` |
| wrapper exit `3` | Compose is not v2 (or < 2.24.4 with `docker = true`) |
| wrapper exit `4` | `--target` is not a git repository |
| wrapper exit `5` | image not built; run `scripts/autonomous build` |
| wrapper exit `75` | the target is already served by a running instance |
| wrapper exit `76` | console port busy; pick another with `--port` |
| wrapper exit `77` / `78` | engine sidecar refused / not ready within `AUTONOMOUS_ENGINE_TIMEOUT` (60 s) |
| wrapper exit `79`–`82` | `--published` problems: wrong command, root host, image not found, registry denied |
| wrapper exit `83` | the target has no `.autonomous.toml`; run `scripts/autonomous init --target <repo>` |
| wrapper exit `84` | the target image build failed; the output names the step and the log path |
| wrapper exit `85` | a declared registry's `AUTONOMOUS_REGISTRY_TOKEN_<NAME>` is unset or too short |
| wrapper exit `86`–`92` | `init` refusals and failures; see `docs/runbook.md` |
| `autonomous refuses to start outside its container` | you ran `iex -S mix` on the host; use `scripts/autonomous shell` |
| `{:error, {:preflight, [{:no_origin, repo}]}}` | add an `origin` remote to the target |
| `{:error, {:ambiguous_breakdown_package, slugs}}` | several packages; pass `slug:` |
| `{:error, {:parked_run, run_id, [:continue, :end]}}` | decide with `continue_run/0` or `end_run/0` |
| boot aborts naming `AUTONOMOUS_PR_WORKFLOW` or similar | remove the retired variable from `.env` |

## Next

- `docs/runbook.md` — the full operator runbook.
- `docs/container.md` — login, system packages, persistent volumes, engine
  sidecar, release image.
- `docs/enforcement.md` — what the target may and may not commit.
- `docs/breakdown-format.md` — the breakdown file contract.
