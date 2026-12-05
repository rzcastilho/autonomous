# Quickstart: validating "init opens a pull request"

## Prerequisites

- Spec 061 merged into this branch's base; constitution 15.0.0 landed (first task).
- `mise exec -- mix compile` clean (`warnings_as_errors`); python3 >= 3.11; `flock`.
- For the hand smoke only: a disposable GitHub repository you can push to and open pull requests on,
  `gh auth login` on the host, an SSH agent with a key (or `GH_TOKEN`), and the dev or release image built.

## Default suite (no network, no GitHub)

```bash
mise exec -- mix test test/autonomous/init/                 # prepare (steps 0, 3, 4), publish, cli exit codes
mise exec -- mix test test/autonomous/target_init_py_test.exs          # body subcommand, report outcomes
mise exec -- mix test test/autonomous/container_init_cli_test.exs      # wrapper: 90/92 pass-through + state dir removed,
                                                            # publish run argv, 91 output, success output
mise exec -- mix test test/autonomous/report_test.exs       # new reasons render with next actions
mise exec -- mix test                                       # full suite: other commands byte-identical
```

| Scenario (spec) | Proven by | Expected |
|-----------------|-----------|----------|
| US1-1..3, SC-001 | `init/publish_test` (bare remote + `gh` seam) + `container_init_cli_test` | branch on the bare remote has one commit touching only `.autonomous.toml`; `gh pr create --head autonomous-init --base main`; URL printed; worktree gone; exit 0 |
| US1-4, SC-005 | `init/publish_test` | checkout HEAD, index and base ref unchanged byte for byte |
| US1-5, FR-004 | `target_init_py_test` body cases | undeclared section omitted; declared without heading ⇒ `no rationale given` |
| US2, SC-002 | `init/prepare_test` with `:publish_facts` | 90; no worktree, branch, `prepare.json`; no session; wrapper removed state dir |
| US3-1/2, SC-003 | `init/publish_test` (remote with diverging `autonomous-init`; `gh` exit 1) | 91; `publish_failed :push_failed` / `:pr_failed` text; branch and worktree kept; no `--force` in any argv; printed commands match the files present |
| US4-1/2, SC-004 | `init/prepare_test` (`gh` seam returns one PR) | 92; URL printed; refs unchanged |
| US4-3/4 | `init/prepare_test` (remote branch present, no PR) | 87 naming `<remote>/autonomous-init` and the delete command |
| FR-013 | `init/prepare_test` (`gh` exit 1; unreachable remote for `ls-remote`) | 88 naming the remote |
| SC-006 | `target_init_py_test` + `init/publish_test` | body without seeded token value or build-log line |
| FR-015 | `session_env_inheritance_test` (unchanged) + `init/publish_test` | no session started in the publish VM |

## Hand smoke (real agent, real GitHub)

```bash
AUTONOMOUS_INIT_PR_SMOKE_REPO=<owner>/<disposable-repo> scripts/container-smoke.sh init-pr
```

Expected: run 1 exits 0 printing `pull request https://github.com/<owner>/<repo>/pull/<n>`; `gh pr view <n>
--json files` lists only `.autonomous.toml`; the body has a `Managers` section and the `Proof` tag. Run 2
exits 92 naming the same URL. The smoke then closes the pull request without merging and deletes the local
branch: run 3 exits 87 naming `origin/autonomous-init` and the delete command. Finally it deletes the remote
branch and the target images, leaving the repository as found.
