# autonomous

An autonomous, spec-driven build pipeline on the BEAM. It drives the GitHub Spec
Kit loop (`specify → clarify → plan → tasks → analyze → implement → converge`)
feature-by-feature through the Claude Code CLI, one feature at a time in its own
git worktree, with per-phase model routing, an Opus reviewer standing in for the
human at `clarify`, a deterministic `analyze` gate over the project
constitution, a stacked pull request per finished feature, and informational
per-phase cost reporting (no budget, no breaker).

Control plane = Jido/OTP. Data plane = the `claude` CLI wrapped by the
`jido_harness` `:claude` provider. Operator surface = `iex` inside the
container plus a Phoenix LiveView console (Mission Control, Runs, Transcripts,
Escalations, Trigger, Configuration) served by the same instance.

## Status

The core pipeline (pure core, harness data plane, feature vertical, control
plane, observability) was validated end to end on the LedgerLite greenfield
backlog. Later work ships as numbered features under `specs/NNN-*/` (currently
through 064), among them: stacked sequential runs (019), the operator console
(020), the containerized runtime (031), the container engine sidecar (046),
attachments (047) and issues (051) for single-spec runs, the target file
`.autonomous.toml` and the target image built from it (052–060), `init`, which
writes the first target file as a pull request (061, 062), and a fixed session
environment (063). `CLAUDE.md` summarizes each.

## Requirements

**Runtime (the container is the only supported way to run the orchestrator):**

- Linux with Docker Engine and Docker Compose v2 (Compose ≥ 2.24.4 for
  `docker = true`). Other container engines are unsupported.
- A host `python3` ≥ 3.11 (every `shell|console|release` start validates
  `.autonomous.toml`) and `flock`.
- Credentials in `.env` (git-ignored, read at run time, never baked into the
  image): `ANTHROPIC_API_KEY` or `CLAUDE_CODE_OAUTH_TOKEN` for the agent (or
  start with `--with-login` to reuse the host's `claude` login), publish with the host
  SSH agent (push) and host `gh auth login` (PRs), both forwarded by the
  wrapper; `GH_TOKEN` is only an optional fallback. See `.env.example`.
- A target repository with an `origin` remote and a committed
  `.autonomous.toml` (see *Target file* below); a start refuses without either.
- `~/.autonomous` on a local disk (the instance lock uses `flock`, which is
  unreliable on NFS/SMB/FUSE).

**Host development (compile and test only):**

- Elixir **1.20.2** / Erlang/OTP **28.5.0.6** via `mise.toml` (`mise install`).
  A host `iex -S mix` is refused at boot; see Quick start.

**Target repository bootstrap (once, in the target, never in a worktree):**

- `specify` CLI **v1.4.2** (the pinned `speckit_version`):
  ```
  uv tool install specify-cli --from git+https://github.com/github/spec-kit.git@v1.4.2
  specify init . --integration claude
  ```
  This creates `.specify/` and the Spec Kit skills under `.claude/skills/`
  (v1.4.2 rejects the older `--integration-options="--skills"`; the `--ai` flag
  family was removed in v0.10). In a directory that is not empty (an existing
  repo, or one after `git init`) it asks to merge; answer `y`. Never run
  `specify init --force` in a worktree (it clobbers `constitution.md`).

## Quick start

```
cp .env.example .env                                   # fill in credentials
scripts/autonomous build                               # once; again after Dockerfile / mise.toml changes
scripts/autonomous init --target /path/to/target-repo  # once per target: opens a PR adding .autonomous.toml
scripts/autonomous shell --target /path/to/target-repo # iex + console; prints the console URL
```

```elixir
iex> {:ok, _} = Autonomous.run()
iex> Autonomous.print_status()
```

Merge the `init` pull request before `shell`. Other wrapper commands:
`console` (detached console, no shell), `release` (detached release instance),
`remote` (interactive remote console into a release; needs a terminal), `rpc`
(evaluate one expression on a release; for scripts), `port` (print the console
address again), `viewer`, `volumes`, `reset-cache`, `stop [--purge]`,
`test [mix test args]`. Run `scripts/autonomous` with no arguments for the full
usage block.

The orchestrator starts **only inside its container**: a host `iex -S mix` or
`mix phx.server` is refused at boot with
`autonomous refuses to start outside its container`.

**`QUICKSTART.md`** walks a new operator from zero to a first run, including
target-repo preparation. **`docs/runbook.md`** covers watching and unblocking a
run (escalations, parked runs, `resolve/1`, `resume/2`, `continue_run/1`).

## Target file

Every start reads exactly one file from the target checkout, `.autonomous.toml`
(exit 83 when it is absent; exit 2 with every violation listed when it is
invalid). It declares:

- `[image]`: OS packages (`apt`), setup steps, toolchain managers, and
  `[image.capabilities]` (`web`, `desktop`, `android`, `docker`). Each start
  builds or reuses a target image from it (exit 84 when the build fails).
- `[[volume]]`: named volumes for toolchains and caches that survive restarts.
- `[[registry]]`: private package registries; the token comes from the host
  variable `AUTONOMOUS_REGISTRY_TOKEN_<NAME>` (exit 85 when it is unusable).
- `[run]`: run defaults (`plan_stack`, per-phase `models`, `analyze`,
  `clarify`, `limits`).

Sessions never install tools by hand: a missing dependency escalates the
feature, and the fix is an edit to this file. Details: `docs/container.md`.

## Run from a published image

No local build needed with a `docker login ghcr.io` (any non-root host UID/GID):

```
scripts/autonomous release --target /path/to/target-repo --published edge   # or X.Y.Z | latest
```

Details, exit codes 79–82 and the local-only variants: `docs/container.md` (*Published images*).

## Configuration

`config/config.exs`, under `:autonomous`: `repo` (set by the wrapper from
`--target`), `specs_root` (default `specs/autonomous`, where breakdown packages
live in the target), `autonomous_root` (default `~/.autonomous`, machine-global
state), per-phase `models` (aliases — see below), `pr_base` /
`pr_remote`, `phase_timeout`, `implement_max_turns`, the `auto_remediation*`
knobs, `interactive_clarify`, `speckit_version`. Per-target values in the
`[run]` table of `.autonomous.toml` override these defaults; a run option
overrides both. `breakdown_dir` and
`worktree_root` are legacy (pre-012) fallbacks and are not read by new runs.

Models are **aliases** (`opus`/`sonnet`), not full strings: the pinned
ClaudeAgentSDK catalog rejects `claude-opus-4-8`. Pin reproducibility with
`ANTHROPIC_DEFAULT_OPUS_MODEL` / `ANTHROPIC_DEFAULT_SONNET_MODEL` in `.env`
(the entrypoint warns when they are unset; no phase routes to `haiku`).

Environment variables (`config/runtime.exs`, read in every env except `:test`):

| Variable | Effect |
|---|---|
| `ANTHROPIC_API_KEY` / `CLAUDE_CODE_OAUTH_TOKEN` | Agent credential (one of them, or `--with-login`). |
| `GH_TOKEN` | Optional fallback for push and `gh pr create` (HTTPS remotes, no agent, keyring-only gh login). Primary path: host SSH agent + host gh login. |
| `ANTHROPIC_DEFAULT_OPUS_MODEL` / `ANTHROPIC_DEFAULT_SONNET_MODEL` | Model pins (recommended). |
| `AUTONOMOUS_PR_BASE` / `AUTONOMOUS_PR_REMOTE` | Base branch / remote of the PR stack (default `main` / `origin`). |
| `AUTONOMOUS_CONSOLE_HOST` / `AUTONOMOUS_CONSOLE_PORT` | Console endpoint (the wrapper publishes it on `127.0.0.1` only). |
| `AUTONOMOUS_SECRET_KEY_BASE` | Release image only; ≥ 64 bytes. |
| `AUTONOMOUS_ATTACHMENT_MAX_FILES` / `_MAX_FILE_BYTES` / `_MAX_TOTAL_BYTES` | Attachment limits (10 / 6 MB / 25 MB). |
| `AUTONOMOUS_REGISTRY_TOKEN_<NAME>` | Token for a `[[registry]]` declared in the target file (host environment). |

`AUTONOMOUS_REPO` and `AUTONOMOUS_ROOT` are set by the wrapper and ignored in
`.env`. `AUTONOMOUS_PR_WORKFLOW`, `AUTONOMOUS_MAX_CONCURRENCY`,
`AUTONOMOUS_BUDGET_USD`, `AUTONOMOUS_CONTAINMENT_PROFILE` and
`AUTONOMOUS_PLAN_STACK` (now `run.plan_stack`) are retired: the app refuses to
boot when any of them is set.

## Docs

- `QUICKSTART.md` — zero to first run.
- `docs/runbook.md` — operator runbook: run, watch, unblock, verify.
- `docs/container.md` — containerized runtime: wrapper, state, console, login,
  system packages, volumes, engine sidecar, release image, web/desktop/Android testing.
- `docs/enforcement.md` — the container is the boundary; session permissions
  and what `TargetPreflight.verify/2` refuses.
- `docs/breakdown-format.md` — the `NNN-*.md` backlog format the parser expects.
- `docs/workflow.md` — the run workflow diagram.
- `docs/harness-contract.md` — observed jido_harness/jido_claude contract.
- `docs/design-constitution.md` — console design tokens and guard rules.
- `CLAUDE.md` — architecture + build/test commands.

## Development

The host stays valid for compile and test. Run everything through mise (the bare shell PATH is a stale Elixir):

```
mise exec -- mix test
mise exec -- mix test --cover
mise exec -- mix test --include integration   # opt-in, hits the real CLI
scripts/autonomous test                       # the suite inside the dev image
```

`warnings_as_errors` is on. The default suite excludes the `:integration` and
`:census` tags.
