# Contract: `init` pre-session checks (container, attempt 1)

Extends `specs/061-init-generates-target-file/contracts/init-session.md` → `Autonomous.Init.Prepare.run/1`.
New steps are 0, 3 and 4; 061 steps keep their order and text. Every step runs before any session, worktree,
branch, image or conversation file exists, and none writes a ref.

| Step | Check | Reason | Exit |
|-----:|-------|--------|-----:|
| 0 | `PublishAuth.preflight(repo, remote)` | `{:init_publish_credential, problems}` | 90 |
| 1 | `Worktree.fetch_base/2` (061) | `{:init_fetch_failed, …}` / `{:init_base_missing, …}` | 88 |
| 2 | `.autonomous.toml` on `<remote>/<base>` (061) | `{:init_file_exists, …}` | 86 |
| 3 | `gh pr list --head autonomous-init --state open --json url,number --limit 10` (`cd: repo`, `PullRequest.gh_env/1`, `timeout -k 2 <s>`) | non-empty ⇒ `{:init_pr_open, urls}`; non-zero exit or bad JSON ⇒ `{:init_lookup_failed, remote, :pull_request, tail}` | 92 / 88 |
| 4 | `Worktree.remote_branch?(repo, remote, "autonomous-init")` = bounded `git ls-remote --exit-code --heads <remote> refs/heads/autonomous-init`, run through `network_invocation/4` with `PublishAuth.publish_env/0` and the mode `PublishAuth.resolve_push_mode/2` gives (the same invocation as `bounded_fetch`), so private SSH and HTTPS-token remotes authenticate | exit 0 ⇒ `{:init_leftover, :remote_branch, %{ref: "<remote>/autonomous-init", remote, repo, base}}`; exit 2 ⇒ continue; other ⇒ `{:init_lookup_failed, remote, :remote_branch, tail}` | 87 / 88 |
| 5 | local branch (061) | `{:init_leftover, :branch, …}` | 87 |
| 6 | worktree (061) | `{:init_leftover, :worktree, …}` | 87 |
| 7-8 | worktree add, `prepare.json` (061) | 061 reasons | 89 |

`<s>` = `Config.refresh_base_timeout_ms/0` in seconds, as for the fetch. Test seams: `:publish_facts` app env
(existing) for step 0; `:gh` option / `:init_gh` app env (`(args, opts) -> {output, exit}`) for step 3.

## Rendered lines (`Report.format_reason/1`, `autonomous: ` prefix, each ends with the next action)

| Reason | Line(s) |
|--------|---------|
| `init_publish_credential` | one line per problem, the existing `{:publish_credential_missing, kind, cause}` text, then `init needs both credentials to open its pull request; nothing was started` |
| `init_pr_open` | `pull request <url> from autonomous-init is still open; review or close it, then run init again` (one line per URL) |
| `init_lookup_failed` (`:pull_request`) | `could not look up pull requests from autonomous-init on <remote>: <tail>; check the remote and the gh login, then run init again` |
| `init_lookup_failed` (`:remote_branch`) | `could not look up branch autonomous-init on <remote>: <tail>; check the remote and its credentials, then run init again` |
| `init_leftover` (`:remote_branch`; `<repo>`, `<remote>`, `<base>` from the term's map) | `branch autonomous-init exists on <remote> with no open pull request; open one with: cd <repo> && gh pr create --head autonomous-init --base <base> --fill, or delete it with: git -C <repo> push <remote> --delete autonomous-init` |

## Wrapper side

`init_session` passes 90 and 92 through like 86/87/88. For every pre-session refusal (86, 87, 88, 90, 92)
the wrapper removes this run's state directory before exiting, so a refusal leaves no state directory
(FR-009, SC-002). `init.lock` and `<state_root>/init/<segment>/` (061) stay.
