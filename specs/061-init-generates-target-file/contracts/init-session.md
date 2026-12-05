# Contract: `init-session` (container side)

## Entrypoint command

`scripts/container-entrypoint.sh init-session` is accepted for both shapes
(`dev:init-session`, `release:init-session`). It runs the same pre-VM steps a session needs, in the existing
order: `target_path_strip`, `account_identity`, identity derivation, `publish_credentials`,
`seed_cli_config`, `trust_workspaces`, `agent_root`, `container_engine` (reports "not requested"; `init`
never starts a sidecar). It does **not** take the instance lock, write `instance.json`, create a cookie or
start a display. Release shape: the identity-lookup secret placeholder also applies to `init-session`
(it serves no HTTP). Then:

- dev: `vm_exec mix autonomous.init`
- release: `exec "$RELEASE_BIN" eval 'Autonomous.Init.Cli.main()'`

Inputs (environment): `AUTONOMOUS_INIT_STATE` (absolute state directory), `AUTONOMOUS_INIT_ATTEMPT`
(`1` | `2`). Anything else ⇒ exit 2 before any work. `<stamp>` = basename of `AUTONOMOUS_INIT_STATE`;
`<segment>` = the identity the container derives at boot (`Instance`); the state directory's parent must be
`<state_root>/init/<segment>`, else exit 2.

## `Autonomous.Init.Cli.main/0`

1. `ContainerGuard.check!/0`.
2. Start `jido_claude` and `Autonomous.Init.Runtime` (PubSub, ConversationRegistry, ConversationSup,
   SessionSup). The `:autonomous` application, the store and the endpoint are never started.
3. Attempt 1: `Init.Prepare.run/1`, then `Init.Session.run/2`. Attempt 2: read `prepare.json`, then
   `Init.Session.run/2` with the feedback.
4. `System.halt(code)`: 0 session ok; 86/87/88 prepare refusals; 89 session failed; 2 bad input.

Every human line goes to stderr with the `autonomous: ` prefix; stdout is unused.

## `Autonomous.Init.Prepare.run/1`

Input: `%{repo, segment, state_dir}` (repo = `Config.repo/0`, segment from the derived identity).
Output: `{:ok, PrepareRecord}` | `{:error, reason}`; each reason maps to one exit code and one rendered line
(`Report.format_reason/1` gains these clauses):

| Step | Check | Reason | Exit |
|-----:|-------|--------|-----:|
| 1 | `Worktree.fetch_base(Config.pr_base(), repo: repo, remote: Config.pr_remote())` | `{:init_fetch_failed, remote, output_tail}` / `{:init_base_missing, "<remote>/<base>"}` | 88 |
| 2 | `git cat-file -e <remote>/<base>:.autonomous.toml` | `{:init_file_exists, "<remote>/<base>"}` | 86 |
| 3 | `refs/heads/autonomous-init` exists | `{:init_leftover, :branch, "autonomous-init"}` | 87 |
| 4 | worktree path exists, or `git worktree list --porcelain` names it | `{:init_leftover, :worktree, path}` | 87 |
| 5 | `git worktree add -b autonomous-init <path> <fork sha>` | `{:init_worktree_add, output}` | 89 |
| 6 | write `prepare.json` | `{:init_state_write, reason}` | 89 |

Rendered lines (FR-019), each ending with the next action:

| Reason | Line |
|--------|------|
| `init_fetch_failed` | `could not fetch <remote> within <s>s: <tail>; check the remote and its credentials, then run init again` |
| `init_base_missing` | `<remote>/<base> does not exist after the fetch; push the base branch or set the PR base, then run init again` |
| `init_file_exists` | `<remote>/<base> already has .autonomous.toml; pull it into <repo> and start with: scripts/autonomous console --target <repo>` |
| `init_leftover` (branch/worktree) | `branch autonomous-init` / `worktree <path>` `is left from a previous init; review it, or remove it with: git -C <repo> worktree remove <path> && git -C <repo> branch -D autonomous-init` |
| `init_worktree_add`, `init_state_write` | the git output or reason, the path, `nothing was committed; fix the cause and run init again` |

No step reads a target file other than through git object/ref queries (FR-005, SC-006). Step 5 creates
the branch from the fetched sha, so the operator's checkout, current branch and local base are untouched
(FR-015). No scaffold assertion (`require_scaffold: false` semantics): `init` targets need no Spec Kit tree.

## `Autonomous.Init.Session.run/2`

Input: the `PrepareRecord`, `attempt` (1|2), `feedback` (`nil` on attempt 1, the text of
`attempt-1.feedback.txt` on attempt 2).

1. `request = PhaseRequest.build_init(cwd: worktree, attempt: n, fork: sha, feedback: text,
   deadline_ms: Config.phase_timeout())` (contracts/init-prompt.md).
2. Identity `%ConversationIdentity{run_id: "init", feature_id: <stamp>, phase: :init, ordinal: n,
   kind: :init, transcript_root: "<state_root>/transcripts/<segment>/init"}`;
   `ConversationSite.open/2` → `Jido.Harness.run_request(:claude, request, [])` →
   `ConversationSite.reduce(capture, fn -> PhaseSession.reduce(stream, deadline) end)`.
   (`conversation_coverage_test` covers the new site.)
3. A `{:session_died, …}` result is restarted once (`SessionRetry.once/2` rule), as its own conversation.
4. Status `ok` ⇔ the folded `PhaseResult` is `:ok` and `PhaseResult.outstanding_work?/1` is false and
   `PhaseResult.stranded_background/1` is empty. Branch drift is not judged here: check 1 reports it.
5. Write `attempt-<n>.session.json` (data-model `SessionRecord`); print
   `attempt <n>  session <ok|failed: reason>  (conversation <path>)` lines.

Cost per session is `Cost.for_phase(:init, result)`: the reported spend, else `Config.cost_estimate(:init)`
(Principle IV); `SessionRecord` stores the sum and `cost_source`. No Ledger (no run).

## Invariants

- No store, no run record, no feature (`Autonomous.Init.*` never aliases `Autonomous.Store` — guard test).
- The session's launch env is `PhaseRequest`'s: shell timeouts, agent-root markers when advertised,
  `SessionPath` `PATH`; no publishing credential (captured by `runtime.exs` before the VM, feature 048).
- The conversation file is owner-only, masked by `CredentialMask` like every session (feature 040/060).
