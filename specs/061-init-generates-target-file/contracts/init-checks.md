# Contract: checks, feedback, commit, report (host side)

`scripts/target_init.py` (python >= 3.11, stdlib only). Subcommands read `prepare.json` from `--state <dir>`
and never read any other file of the target except through `git`, apart from the git control files that
`snapshot`/`scope` hash (research R16; never a working-tree file) (SC-006). Every git call it makes inherits
the wrapper's forced `GIT_CONFIG_*` (`core.fsmonitor=false`, `core.hooksPath=/dev/null`). Running it without
a subcommand exits 2.

## `snapshot --repo <repo> --state <dir> --attempt <n>`

Writes `attempt-<n>.gitdir.json` (data-model `GitdirSnapshot`) atomically, `0600`, before attempt `n`'s
container. Exit 0; 1 when the common dir cannot be resolved.

## Check order (FR-008)

The wrapper runs, per attempt, stopping at the first failure:

| k | Name | Command | Pass | Fail text (captured to `attempt-<n>.check<k>.txt`) |
|--:|------|---------|------|-----------------------------------------------------|
| 1 | `only .autonomous.toml changed` | `target_init.py scope --state <dir>` | exit 0, no output | exit 1; stdout: StrayEntry lines (data-model), then `only .autonomous.toml may change; every other change is stray` |
| 2 | `file validates` | `target_file.py check --repo <worktree> --print-capabilities` | exit 0 | exit 2; the validator's stderr verbatim, closing line included (missing file: the validator's own "not found" text) |
| 3 | `target image builds` | `target_file.py registries --repo <worktree>`, then `target_image.py ensure --repo <worktree> --segment <segment> --base <base image> --state-root <state_root>`, then `target_image.py engine` only when check 2's capabilities line has `docker = true` (start step 5a) | all exit 0; stdout of `ensure` = tag | 85 or 84 (or any non-zero); the producer's stderr verbatim (variable names only / step, 40-line masked tail, log path) |

Output on the terminal: a failing check's output is shown and saved. On a pass, check 1 prints nothing, check
2's stdout (capabilities line, kept for check 3) and stderr (the expected `.autonomous.toml differs from its
committed version` warning) are discarded, and check 3's stderr (build progress) is shown. Each passing
check then prints one `ok` line (contracts/wrapper-init-cli.md).

## `scope --state <dir>`

First, with no git invocation: re-hash the paths of `attempt-<n>.gitdir.json` (plus any new file under
`hooks/`); each difference is a `gitdir <path>` line, and when there is one, print the lines and the closing
line and exit 1 without the git commands below. Then:

```
git -C <worktree> symbolic-ref -q HEAD          → must be refs/heads/autonomous-init
git -C <worktree> rev-list --reverse <fork>..HEAD
git -C <worktree> status --porcelain=v1 -z --untracked-files=all
```

Stray rules: data-model StrayEntry. `.autonomous.toml` entries (`??`, ` M`, `A `, `AM`, …) are not stray;
a rename or copy is stray when either side is another path. Exit 0 clean, 1 stray, 2 usage or git failure.

## `feedback --state <dir> --attempt 1 --check <k>`

Writes `attempt-1.feedback.txt` (data-model Feedback) atomically, `0600`. Exit 0.

## `commit --state <dir>`

```
git -C <worktree> add -f -- .autonomous.toml
git -C <worktree> -c user.name=autonomous -c user.email=orchestrator@speckit.local \
    commit --no-verify -m "chore: add .autonomous.toml (scripts/autonomous init)" -- .autonomous.toml
git -C <worktree> show --name-status --format= HEAD   → must be exactly "A\t.autonomous.toml"
```

`-f` because a target may ignore the file. The post-commit check enforces SC-003 (one commit, one path)
even if something raced the worktree; on mismatch it exits 1 and the wrapper reports 89 (the commit stays
for inspection, nothing is pushed). No push, no pull request (FR-014).

## `report --state <dir> --outcome committed|failed [--reason session_failed|check_failed|commit_failed|interrupted] [--check <k>]`

Writes `result.json` (data-model InitResult) and prints the closing lines of the wrapper contract, with the
summed cost and `(reported)` or `(estimate)` from the `SessionRecord.cost_source` values. Exit 0.
