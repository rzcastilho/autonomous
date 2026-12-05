# Data model: Init generates the target file

No Mnesia change (schema stays v11). `init` persists only host files under the state root, the
conversation files, and one git commit in the target repository.

## InitRun (state directory)

One per `init` invocation: `<state_root>/init/<segment>/<stamp>/`, mode `0700`, created by the wrapper
after the host lock is taken. `<stamp>` is `YYYYMMDDTHHMMSSZ` (UTC). Never deleted by `init`.

| File | Writer | Content |
|------|--------|---------|
| `attempt-<n>.gitdir.json` | host (`target_init.py snapshot`) | `GitdirSnapshot` (below), taken before attempt `n`'s container |
| `prepare.json` | container (`Init.Prepare`) | `PrepareRecord` (below) |
| `attempt-<n>.session.json` | container (`Init.Session`) | `SessionRecord` |
| `attempt-<n>.check<k>.txt` | host (wrapper) | captured output of check `k` (1-3), verbatim, only when it failed |
| `attempt-1.feedback.txt` | host (`target_init.py feedback`) | `Feedback` text, input of attempt 2 |
| `result.json` | host (`target_init.py report`) | `InitResult` |

Files are written atomically (temp file + rename), mode `0600`. `n` ∈ {1, 2}; `k` ∈ {1, 2, 3}.

The lock file `<state_root>/init/<segment>/init.lock` sits beside the stamped directories and is shared by
every invocation for the segment.

The container learns `<stamp>` as the basename of `AUTONOMOUS_INIT_STATE` and `<segment>` from the identity
it derives at boot (`Instance`, the same derivation the wrapper's `lookup_identity` printed); `Init.Cli`
refuses with 2 when the state directory's parent is not `<state_root>/init/<segment>`.

## GitdirSnapshot (`attempt-<n>.gitdir.json`, version 1)

| Field | Type | Rule |
|-------|------|------|
| `version` | int | `1` |
| `common_dir` | string | absolute `git rev-parse --git-common-dir` of the target, resolved before attempt 1 |
| `files` | object | path relative to `common_dir` ⇒ sha256 hex, or `"absent"`: `config`, each file under `hooks/`, `info/attributes`, `worktrees/init/config.worktree` |

`scope` re-hashes the same paths plus any new file under `hooks/` by direct reads (no git invocation).

## PrepareRecord (`prepare.json`, version 1)

| Field | Type | Rule |
|-------|------|------|
| `version` | int | `1` |
| `repo` | string | absolute target checkout path |
| `segment` | string | instance segment |
| `remote` | string | `Config.pr_remote/0` |
| `base` | string | `Config.pr_base/0` |
| `base_ref` | string | `"<remote>/<base>"` |
| `fork` | string | full sha of `base_ref` after the fetch; the dedicated branch starts here |
| `branch` | string | `autonomous-init` |
| `worktree` | string | `<state_root>/worktrees/<segment>/init` |

Written only after every refusal passed and `git worktree add -b autonomous-init <worktree> <fork>`
succeeded. On a refusal it is not written.

## SessionRecord (`attempt-<n>.session.json`, version 1)

| Field | Type | Rule |
|-------|------|------|
| `version` | int | `1` |
| `attempt` | int | 1 or 2 |
| `status` | string | `ok` \| `failed` |
| `reason` | string \| null | `Report.format_reason/1` text when `failed` (deadline, session died, error) |
| `conversations` | [string] | absolute conversation file paths, in start order (two when session death restarted it once) |
| `capture` | [string] | per conversation: `captured` \| `partial` \| `not_captured` |
| `cost_usd` | number | `Cost.for_phase(:init, result)` amount, summed over the attempt's session(s) |
| `cost_source` | string | `actual` when every session of the attempt reported spend, else `estimate` |
| `model` | string | the routed alias for `:init` |

## Feedback (`attempt-1.feedback.txt`)

Plain text, built by the host from the first failing check:

```
check <k> (<name>) failed:
<captured text of attempt-1.check<k>.txt, verbatim>
```

`<name>` ∈ `only .autonomous.toml changed` | `file validates` | `target image builds`. The text was already
masked by its producer (`target_image.py` masks registry tokens; check 1 and 2 output holds no secret).
The container embeds it in the retry prompt (contracts/init-session.md).

## StrayEntry (check 1 output)

One line per stray item, in this order: gitdir, branch, commits, paths. When any `gitdir` line exists,
`scope` stops there and runs no git command.

| Kind | Line | Source |
|------|------|--------|
| gitdir | `gitdir <path relative to common_dir>` | a `GitdirSnapshot` entry whose hash or presence changed, or a new file under `hooks/` |
| branch | `branch <name>` or `branch (detached)` | `HEAD` is not `refs/heads/autonomous-init` |
| commit | `commit <short sha> <subject>` | each commit in `<fork>..HEAD`, oldest first |
| path | `<XY> <path>` or `<XY> <old> -> <new>` | each porcelain v1 entry touching a path other than `.autonomous.toml` (untracked `??` included, ignored excluded) |

Empty output ⇔ check 1 passes.

## InitResult (`result.json`, version 1)

| Field | Type | Rule |
|-------|------|------|
| `version` | int | `1` |
| `outcome` | string | `committed` \| `failed` |
| `branch`, `worktree` | string | from `PrepareRecord` |
| `commit` | string \| null | sha of the commit adding `.autonomous.toml`, `committed` only |
| `reason` | string \| null | `failed` only: `session_failed` \| `check_failed` \| `commit_failed` \| `interrupted` |
| `failed_check` | int \| null | last failing check (1-3) when `reason` is `check_failed`, else `null` |
| `attempts` | int | 1 or 2 (attempts started) |
| `conversations` | [string] | every attempt's conversation paths, in order (those recorded so far on an interrupt) |
| `cost_usd` | number | sum of the attempts' `SessionRecord.cost_usd` |
| `cost_source` | string | `actual` when every attempt is `actual`, else `estimate` |

## State transitions

```
refused (86/87/88, nothing created)
prepared ── session 1 ok ── checks pass ───────────────────────────► committed (0)
   │              │
   │              └─ check k fails ── feedback ── session 2 ok ── checks pass ► committed (0)
   │                                                   │
   │                                                   └─ check fails ────────► failed (89, worktree kept)
   └─ session failed (either attempt) ────────────────────────────────────────► failed (89, worktree kept)
interrupt at any point after prepared ─────────────────────────────────────────► failed (89, reason interrupted,
                                                                                    no later step, worktree kept)
```

The retry budget is one attempt per invocation; `failed` never starts a third attempt. Inside an attempt, a
session that died is restarted once (existing `SessionRetry.once/2` rule), so an invocation runs at most
four sessions.

## Changed existing entities

- `ConversationIdentity.@kinds` gains `:init`; an init identity is
  `%{run_id: "init", feature_id: <stamp>, phase: :init, ordinal: n, kind: :init, transcript_root:
  "<state_root>/transcripts/<segment>/init"}` (`repo_id` `nil`).
- `Config.model_for(:init)` defaults to `"opus"` and `Config.cost_estimate(:init)` to `0.60` when the
  configured maps lack `:init`; `@default_models`, `@default_cost_estimates` and `config/config.exs` gain no
  entry, so `Config.models()` (and every recorded run setting) is unchanged. `RunDefaults` and
  `target_file.py` routed phases do not gain `init`.
