# Contract: `scripts/autonomous init`

```
scripts/autonomous init --target <repo> [--with-login] [--no-ssh-agent]
```

Every other option (`--port`, `--docker`, `--published`, `--viewer`, `--android`, `--apt`, `--agent-root`,
`--purge`, `--volume`, `--engine`, `--release`, `--web`, `--desktop`) is refused as `unknown option` (2).
The usage text gains one line:

```
  init --target <repo>                   an agent writes a first .autonomous.toml on branch
                                         autonomous-init, proven to validate and build (feature 061)
```

## Sequence

| Step | Action | On failure |
|-----:|--------|------------|
| 1 | parse options | 2 |
| 2 | Docker Compose v2 | 3 |
| 3 | `resolve_target` | 4 |
| 4 | `<repo>/.autonomous.toml` exists (`-e` or `-L`) — no docker call | 86: `<repo> already has .autonomous.toml (in the checkout); init writes only a first file. Edit it and start with: scripts/autonomous console --target <repo>` |
| 5 | `python3` >= 3.11 and `flock` present | 2, naming the missing tool |
| 6 | `identity_image` (dev, release, recorded published) → base image + service; `lookup_identity` → segment | 5 (unchanged text) / 1 |
| 7 | `flock -n 8` on `<state_root>/init/<segment>/init.lock` | 87: `another init is running for <repo> (branch autonomous-init, worktree <worktree>); wait for it to finish, then run init again` |
| 8 | create `<state_root>/init/<segment>/<stamp>/` (0700); from here `trap` INT/TERM (below) | 1 |
| 9 | SSH-agent and gh-login overlays exactly as for `shell` (feature 048) | notes only |
| 9a | `target_init.py snapshot --repo <repo> --state <dir> --attempt 1` (research R16) | 1 |
| 10 | attempt 1: `docker compose -p autonomous-<segment> <files> run --rm --no-deps -T -e AUTONOMOUS_INIT_STATE=<dir> -e AUTONOMOUS_INIT_ATTEMPT=1 <service> init-session` | container exit code passed through for 86/87/88 (the container prints the reason and the next action); any other non-zero ⇒ 89 |
| 11 | checks 1-3 (contracts/init-checks.md); all pass ⇒ step 14 | |
| 12 | `target_init.py feedback`; `snapshot --attempt 2`; attempt 2 = step 10 with `AUTONOMOUS_INIT_ATTEMPT=2` | session failed ⇒ 89 |
| 13 | checks 1-3 again; any failure ⇒ 89 | 89 |
| 14 | `target_init.py commit` | 89 |
| 15 | `target_init.py report` prints the result; exit 0 | |

No step before 10 creates a branch, worktree, image, container (other than the `--rm` identity lookup),
network or volume. Steps 10-14 never touch the operator's checkout, its current branch or its base branch.

**Host git hardening (FR-009a).** Steps 11-14 run with `GIT_CONFIG_COUNT=2`,
`GIT_CONFIG_KEY_0=core.fsmonitor`, `GIT_CONFIG_VALUE_0=false`, `GIT_CONFIG_KEY_1=core.hooksPath`,
`GIT_CONFIG_VALUE_1=/dev/null` exported for every child (`target_init.py`, `target_file.py`,
`target_image.py`). Steps 1-9a are unchanged from today's git use.

**Registry tokens (FR-011).** Before `target_image.py ensure`, the wrapper prints, per declared registry,
`autonomous: check 3  hands $AUTONOMOUS_REGISTRY_TOKEN_<NAME> to build steps written by the agent (not yet reviewed)`.

**Interrupt.** After step 8, SIGINT/SIGTERM stops the running child (a `--rm` container stops with it), runs
no later step, calls `target_init.py report --outcome failed --reason interrupted`, and exits 89. Nothing is
committed; the worktree (if prepared) is kept. An interrupted attempt container's exit (130/143) is treated
the same way.

## Output (stdout, `autonomous: ` prefix like every wrapper line)

Success:

```
autonomous: init     <repo>
autonomous: base     <remote>/<base> @ <fork short sha>
autonomous: worktree <worktree>
autonomous: attempt 1  session ok  (conversation <path>)
autonomous: check 1  only .autonomous.toml changed  ok
autonomous: check 2  file validates  ok
autonomous: check 3  target image builds  ok (<tag>)
autonomous: committed <short sha> on autonomous-init (adds .autonomous.toml)
autonomous: conversations
autonomous:   <path attempt 1>
autonomous: cost     $<sum> (reported)            # "(estimate)" when any attempt used the :init estimate
autonomous: next     review the file and the rationale, then push the branch (pushing is a later slice)
```

Failure (exit 89) ends with (first line by `reason`: `check <k> (<name>) failed twice` | `attempt <n>
session failed` | `commit failed` | `interrupted`):

```
autonomous: init did not produce a proven file: check <k> (<name>) failed twice
autonomous: worktree kept for inspection: <worktree> (branch autonomous-init, nothing committed)
autonomous: conversations
autonomous:   <path attempt 1>
autonomous:   <path attempt 2>
autonomous: cost     $<sum> (reported|estimate)
autonomous: next     read the conversations; remove the leftover with: git -C <repo> worktree remove <worktree> && git -C <repo> branch -D autonomous-init
```

The failing check's own text (stray lines, validator block with its closing line, or the 84/85 text) is
printed as it happens, before these lines.

## Exit codes (header comment of `scripts/autonomous` gains 86-89)

| Code | Meaning |
|-----:|---------|
| 0 | file committed on `autonomous-init` |
| 2, 3, 4, 5 | unchanged meanings |
| 86 | `.autonomous.toml` already exists in the checkout or on `<remote>/<base>` |
| 87 | another `init` holds the target, or branch `autonomous-init` / the init worktree already exists |
| 88 | `<remote>` could not be fetched within the bound, or `<remote>/<base>` does not exist after the fetch |
| 89 | no proven file: a session failed, a check failed twice, the commit failed, or the operator interrupted; worktree kept |

## Byte-identity (FR-020, SC-008)

The `case "$cmd"` allow-list, the option parser and the overlay block for SSH agent / gh login gain `init`
only. For every other command the argv sequence recorded by `StubDocker` and every printed line stay
byte-identical (asserted by the existing CLI tests, unchanged).
