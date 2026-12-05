# Quickstart: validate `scripts/autonomous init`

Prerequisites: Linux host with Docker Engine + Compose v2, `python3` >= 3.11, `flock` (util-linux), a base
image (`scripts/autonomous build`), agent credentials in `.env` or `--with-login`, and the toolchain trusted
(`mise trust mise.toml`). Contracts: [wrapper-init-cli](contracts/wrapper-init-cli.md),
[init-session](contracts/init-session.md), [init-checks](contracts/init-checks.md),
[init-prompt](contracts/init-prompt.md). Record shapes: [data-model](data-model.md).

## 1. Hermetic suite

```bash
mise exec -- mix test test/autonomous/init test/autonomous/container_init_cli_test.exs \
  test/autonomous/target_init_py_test.exs test/autonomous/init_schema_parity_test.exs \
  test/autonomous/run_defaults_parity_test.exs test/autonomous/conversation_coverage_test.exs
mise exec -- mix test        # whole suite: every other command's argv unchanged (SC-008)
```

Expected: green. The CLI test covers refusal order and codes (86 checkout, 87 lock/leftover, 88 fetch, 86
remote), the retry flow (stubbed attempt 1 writes an unknown key; `attempt-1.feedback.txt` holds the
validator text; stubbed attempt 2 writes a valid file; one commit adding only `.autonomous.toml`), the
second-failure path (89, worktree kept, no third container run), the interrupt path (89, `reason:
interrupted`), the printed conversation paths, and host git hardening (a planted fsmonitor or hook is
reported as `gitdir` stray and never runs).

## 2. Refusals by hand (no session, nothing created)

```bash
t=$(mktemp -d) && git -C "$t" init -q && touch "$t/.autonomous.toml"
scripts/autonomous init --target "$t"; echo $?      # 86, names the checkout; no docker call
rm "$t/.autonomous.toml"
scripts/autonomous init --target "$t"; echo $?      # 88: no remote to fetch, names the remote
git -C "$t" branch --list autonomous-init           # empty
```

## 3. Real agent (SC-001), by hand

```bash
scripts/container-smoke.sh init
```

The smoke copies `test/fixtures/init_target/` (`mise.toml`, `.github/workflows/ci.yml` installing
`libpq-dev`) into a temporary repository with a local bare remote, runs `init`, and asserts:

- exit 0; `autonomous-init` has one commit over `<remote>/main` whose only path is `.autonomous.toml`;
- the file declares a manager with `files = ["mise.toml"]` and `apt` containing `libpq-dev`, and no
  `[image.capabilities]`, `[[volume]]` or `[[registry]]` table, and a `[run]` table with at most `plan_stack` (the pinned Python is its only evidence);
- the printed cost line ends with `(reported)` or `(estimate)`;
- a target image `autonomous-target-<segment>:<hash>` exists; the operator checkout and `main` are unchanged;
- `<state_root>/instances/<segment>/mnesia` gained no run record (no store was opened);
- every printed conversation path exists, is `0600`, and its last assistant message has a `##` section per
  table;
- a second `init` exits 87 naming the branch and the worktree.

Then, after merging the branch into the fixture's `main` and pulling:

```bash
scripts/autonomous console --target <fixture>       # same base image as init: reuses the image init proved (no "building" line)
```

## 4. Cleanup

```bash
git -C <repo> worktree remove <state_root>/worktrees/<segment>/init
git -C <repo> branch -D autonomous-init
scripts/autonomous stop --target <repo> --purge     # removes the target images of the segment
```
