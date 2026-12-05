# Research: Init opens a pull request

All decisions below build on spec 061 as shipped (`scripts/autonomous` `init`, `Autonomous.Init.*`,
`scripts/target_init.py`). No NEEDS CLARIFICATION remained in the spec; the two items it deferred to the
plan (credential check order, where publishing runs) are R1 and R2.

## R1 — Where the push and the pull request run

**Decision**: A third, optional container run of the existing `init-session` entrypoint with
`AUTONOMOUS_INIT_ATTEMPT=publish`, after the host commit (wrapper step 16). `Autonomous.Init.Cli` dispatches
it to `Autonomous.Init.Publish.run/1`, which starts no session and no `Init.Runtime`: it only runs
`git push` and `gh pr create` with `PublishAuth.command_env/3`.

**Rationale**: The publishing credential (SSH agent socket, read-only `gh` login, `GH_TOKEN`) is mounted
only into agent services and captured into `:publish_env` by `config/runtime.exs`, then deleted from the OS
environment. The init container already gets these overlays (061 step 9, for the fetch). The push, the
pull request and the publish-failure wording (`PublishAuth`, `PullRequest.open/2`,
`PublishOutcome.describe/1`) are Elixir and already tested. Reusing them is what FR-009/FR-010 ask ("the
same assessment", "the existing wording"). No session runs in this container, so FR-015 holds by
construction.

**Alternatives considered**:
- Host-side `git push` / `gh pr create` from the wrapper: the host may have no `gh`, no agent socket in the
  shape the container sees, and no `CredentialMask`; it would be a second publishing implementation.
- Publishing inside the attempt container right after the session: the commit happens on the host after
  checks 1-3, so the attempt container has exited by then.
- A new entrypoint command `init-publish`: two more allow-list lines in the entrypoint and the wrapper for
  no gain; one more accepted value of an existing input is smaller.

## R2 — Pre-session checks: order, place, and the state directory

**Decision**: All new pre-session checks run in `Init.Prepare.run/1` (attempt-1 container), before any
existing 061 step creates anything, in this order:

| # | Check | Outcome |
|--:|-------|---------|
| 0 | `PublishAuth.preflight(repo, remote)` | 90 |
| 1 | `Worktree.fetch_base/2` (061) | 88 |
| 2 | `.autonomous.toml` on `<remote>/<base>` (061) | 86 |
| 3 | open pull request from `autonomous-init` (`gh pr list`) | 92, lookup failure 88 |
| 4 | `autonomous-init` on the push remote (`git ls-remote`) | 87, lookup failure 88 |
| 5 | local branch `autonomous-init` (061) | 87 |
| 6 | init worktree (061) | 87 |

The wrapper removes this run's state directory (`<state_root>/init/<segment>/<stamp>/`, which holds only
the step-9a git snapshot at that point) whenever the attempt-1 container exits with a pre-session refusal
(86, 87, 88, 90, 92).

**Rationale**: The credential check needs `:publish_env`, which only the container VM has, so it cannot run
in the wrapper before step 8 without a separate container boot. Putting it first in `Prepare` keeps one
container run and still precedes any session, worktree, branch, image or conversation file. The state
directory is created by the wrapper before the container (the container needs it as input); removing it on
a refusal satisfies FR-009/SC-002 ("no state directory") with one rule for every pre-session refusal,
instead of a special case for 90/92. Credential first: the PR lookup needs the `gh` credential, and the
fetch needs the push credential's mode. Remote file (86) before the PR lookup: a merged pull request is a
file on the base, which spec 061 already refuses (US4 scenario 5). The open pull request (92) precedes both
leftover-branch checks because a successful `init` keeps the local branch (FR-007) and the pushed remote
branch, so a re-run with the pull request still open must report it, not refuse as a leftover (FR-020).
The remote-branch check precedes the local one so that, when both exist (push succeeded, pull request
failed), the message names how to open the pull request.

**Alternatives considered**:
- A separate `init-preflight` container before step 8: a full BEAM boot (seconds) for every `init`, only to
  avoid creating and then removing an empty-ish directory.
- Moving state-directory creation into the container: the host snapshot (061 R16) must be taken before the
  container runs and is written into that directory.
- Keeping the state directory on refusal: contradicts FR-009 and SC-002 as written.

## R3 — Looking up the remote init branch

**Decision**: `git ls-remote --exit-code --heads <remote> refs/heads/autonomous-init`, bounded with the same
`timeout -k 2 <s>` and `network_invocation` environment as `bounded_fetch`, including the
`PublishAuth.resolve_push_mode/2` mode, so SSH-agent and HTTPS-token remotes authenticate (new
`Worktree.remote_branch?/3` sharing that helper). Exit 0 ⇒ present (87); exit 2 ⇒ absent; anything else ⇒ lookup failure (88).

**Rationale**: `fetch_base` runs `git fetch <remote>` without `--prune`, so a stale
`refs/remotes/<remote>/autonomous-init` survives a branch deleted on the remote and would refuse a clean
re-run. `ls-remote` asks the remote directly, changes no ref, and its exit code distinguishes absent from
failed (FR-013).

**Alternatives considered**: `git fetch --prune` in `fetch_base` (changes 061's fetch and prunes the
operator's other stale refs, a write the operator did not ask for); reading the remote-tracking ref (stale,
see above).

## R4 — Looking up an open pull request

**Decision**: `gh pr list --head autonomous-init --state open --json url,number --limit 10`, run with
`cd: repo` and `PullRequest.gh_env/1` (same repository inference as `PullRequest.open/2`), bounded with
`timeout`. Non-zero exit or unparsable JSON ⇒ `{:init_lookup_failed, remote, :pull_request, tail}` (88).
A non-empty list ⇒ `{:init_pr_open, [url, …]}` (92), every URL printed. A runner seam (`:gh` option /
`:init_gh` app env) replaces the command in tests. The same runner reaches pull-request creation through a
new `PullRequest.open/3` (`:gh` option, default `System.cmd`); `open/2` delegates with `[]`, so feature
runs are byte-identical and `Init.Publish` tests stub `gh` the same way as Prepare's.

**Rationale**: The same `gh` binary, login and repository inference as the existing publisher, so a
target whose feature pull requests work also works for `init`. `--head` filters by head branch name.

**Alternatives considered**: GraphQL through `IssueReader` (issue-specific contract, no reuse); the REST
API with a token (needs a token, while the login path has none).

## R5 — The push: never force

**Decision**: New `Worktree.push_new/3` (`repo`, `remote`, `branch`): one
`git push <remote> refs/heads/<branch>:refs/heads/<branch>`, no `-u`, no `--force`, no lease, with
`PublishAuth.resolve_push_mode/2` and `network_invocation`. Any non-zero exit ⇒
`{:publish_failed, :push_failed, %{branch, remote, output}}` through the existing normalisation shape.

**Rationale**: `Worktree.push/2` uses `--force-with-lease` when the remote-tracking ref equals the remote
head. If the operator fetched between `init`'s prepare and publish and someone else had created
`autonomous-init`, that lease would pass and overwrite their branch — a force push FR-011 forbids. A plain
push is rejected by the remote whenever the branch exists with other history (edge case "different
content"). No `-u`: it would write `branch.autonomous-init.*` into the target's `.git/config`, a second
write into the target beyond the one commit.

**Alternatives considered**: reusing `push/2` (lease = force in the race above); adding a `:no_force`
option to `push/2` (two behaviours in one function that feature runs depend on).

## R6 — The pull request body: where each part comes from

**Decision**:
- **Rationale text**: `Init.Session` stores the closing message (`PhaseResult.final_text` of the attempt's
  last session) in `attempt-<n>.session.json` as `closing`, passed through `CredentialMask.mask(text, CredentialMask.pairs())` in the
  container, the same masking the conversation recorder applies.
- **Sections**: host `target_init.py body` reads the committed `.autonomous.toml` from the worktree with
  `tomllib` and lists the declared sections in a fixed order: `image.manager` (managers), `image.apt`
  (system packages), `image.capabilities` (any capability on), `image.setup` (setup steps), `volume`,
  `registry`, `run`. It splits the closing message of the committed attempt on `## <heading>` lines and
  takes, per declared section, the text under the heading with exactly that name. A declared section with no
  heading or an empty one gets `no rationale given`. A heading for an undeclared section is dropped. An
  undeclared section is omitted. Each declared manager whose `name` starts no line under
  `## image.manager` gets the fixed line `- <name>: no rationale given` (FR-004 is per manager, not per
  heading; matching rule in contracts/init-pr-body.md).
- **Fixed text**: what the file is; the proof image tag (passed by the wrapper from check 3); per declared
  registry its `name`, `ecosystem` and the variable name `AUTONOMOUS_REGISTRY_TOKEN_<NAME>`
  (`target_file.py registry_variable`); and that the file takes effect when it is in the operator's checkout
  and the container is started again.
- **Masking again**: the publish container applies `CredentialMask.mask(body, CredentialMask.pairs())` to the whole body before `gh`
  and writes the masked body back to `pr-body.md` (0600), the file the hand-publish instruction names.

**Rationale**: FR-005 forbids `init` writing or inferring rationale; sections come from the file's own
tables (FR-003); only Python has a TOML parser here (`tomllib`; no Elixir TOML dependency), and the host
already reads the proposed file for checks 2 and 3. Masking at capture uses the session container's
environment, which is where any secret the agent could have seen lives; masking again before `gh` uses the
publish VM's pairs (agent CLI tokens, `PublishAuth.mask_pairs/0`, registry tokens in its environment). No build output reaches the body: only the tag string from check 3.

**Alternatives considered**: reading the closing message back from the conversation file (format v2 parsing
duplicated in Python); building the body in Elixir (needs a TOML dependency); letting the agent write the
body (a second agent-written artifact to validate).

## R7 — Closing-message headings in the prompt

**Decision**: `priv/prompts/init.md` "Closing message" names the exact headings: `## image.manager` (one
line per manager, starting with its `name`), `## image.apt`, `## image.capabilities`, `## image.setup`,
`## volume`, `## registry`, `## run`, each only for what the file declares, listing the repository files and
lines that justify each entry. `## version` is dropped (no rationale to give).

**Rationale**: R6 matches headings exactly; 061's wording (`## image`, "for example") does not name
managers, packages and setup separately, which FR-003/FR-004 require. `init_schema_parity_test` covers
`init_schema.md` only and is unaffected.

## R8 — Body size

**Decision**: Cap the body at 60,000 bytes of UTF-8. Over the cap, cut the longest rationale section at a
line boundary, repeatedly, until it fits; each cut section ends with
`(cut at <n> lines; full text in <conversation path>)` and the body gains one line saying sections were cut.

**Rationale**: GitHub's pull-request body limit is 65,536 characters; bytes ≥ characters, so a byte cap
under it is always safe, and it keeps the `--body` argument well under Linux's 128 KiB single-argument
limit (`PullRequest.build_args/1` passes the body as one argument).

## R9 — Outcomes, exit codes and the hand-publish instruction

**Decision**: `Init.Publish.run/1` writes `publish.json` and exits 0 (published) or 91 (push or pull request
failed; the container prints `PublishOutcome.describe/1` text). The wrapper then runs `target_init.py report`
with `--outcome published --url <url>` or `--outcome publish_failed`:
- published: removes the worktree on the host (`git -C <repo> worktree remove <wt>`, hardened env; failure
  prints one warning naming the worktree and the git output, exit stays 0), prints the URL.
- push failed: prints `git -C <repo> push <remote> autonomous-init` and then the `gh pr create` line.
- pull request failed: prints only `cd <repo> && gh pr create --head autonomous-init --base <base> --title
  '<title>' --body-file <state>/pr-body.md`.
- interrupt during publish: exit 91, reason `interrupted`; the next run's 87 names how to finish.
- body step failed (no publish ran, no `pr-body.md`): prints the push line and
  `cd <repo> && gh pr create --head autonomous-init --base <base> --fill`, both runnable as printed.

Exit codes: 90 (credential), 91 (publish failure after a proven, committed file), 92 (open pull request),
88 (lookup failure). 86-89 keep their 061 meanings.

**Rationale**: FR-010/FR-019. A publish interrupt cannot use 89 ("no proven file"): the file is proven and
committed. The printed commands use only real identifiers and a file that exists (SC-003).

## R10 — Constitution 15.0.0

**Decision**: MAJOR amendment landing before implementation (first task):
- Principle III limit (3): `init` proposes the file as one commit on the dedicated branch and publishes it as
  a pull request; the orchestrator's publishing step pushes only that branch, never with force, and opens one
  pull request whose body is fixed text plus the agent's masked closing message. The agent's session never
  holds the publishing credential. Removes "(publishing it as a pull request is a later slice)".
- Principle III limit (1): `init` reads the proposed file from its own worktree to validate, build and
  describe it in the pull request body.

**Rationale**: Same class as 8.0.0-14.0.0 (a MUST-level limit relaxed). The publishing-credential bullet is
unchanged: the publish container is an orchestrator process, not a session.

## R11 — Testing without GitHub

**Decision**: Default suite: temp repos with a local bare remote (push accepted; push rejected by a remote
branch with other history); `gh` through the runner seam (lookup ok/empty/failed; create ok/failed);
`:publish_facts` app env for the credential assessment; `StubDocker` for the wrapper (exit-code
pass-through, state-directory removal, publish run argv, printed lines); `target_init_py_test` for `body`.
Hand smoke `scripts/container-smoke.sh init-pr` against a disposable GitHub repository named by
`AUTONOMOUS_INIT_PR_SMOKE_REPO` (skips when unset), closing the pull request and deleting the branch
afterwards.
