# Contract: `scripts/autonomous init` (delta over spec 061)

Command line and options unchanged. Usage line becomes:

```
  init --target <repo>                   an agent writes a first .autonomous.toml, proven to validate and
                                         build, and opens it as a pull request (features 061, 062)
```

## Sequence (061 steps unchanged unless listed)

| Step | Change |
|-----:|--------|
| 10 | attempt-1 container exit 90 or 92 passed through like 86/87/88; on any of 86/87/88/90/92 the wrapper removes this run's state directory, then exits with that code (contracts/init-preflight.md) |
| 14 | commit (061) |
| 15a | **new** `target_init.py body --state <dir> --tag <tag>` (contracts/init-pr-body.md); non-zero ⇒ `report --outcome publish_failed --reason body`, the failure block with the `--fill` hand-publish lines (contracts/init-publish.md), exit 91; no publish container |
| 16 | **new** publish container (contracts/init-publish.md) |
| 17 | **new** on 0: hardened `git -C <repo> worktree remove <worktree>` |
| 15 → 18 | `target_init.py report --outcome published|publish_failed …` replaces `--outcome committed` |

Interrupt after step 14: stop the child, `report --outcome publish_failed --reason interrupted`, exit 91.

## Exit codes (header comment gains 90-92)

| Code | Meaning |
|-----:|---------|
| 0 | pull request opened |
| 86-89 | unchanged (061) |
| 88 | also: the open-pull-request or remote-branch lookup failed |
| 87 | also: `autonomous-init` exists on the push remote with no open pull request |
| 90 | push or pull-request credential missing; nothing started |
| 91 | publish failed after a proven, committed file; branch and worktree kept |
| 92 | a pull request from `autonomous-init` is still open; nothing started |

## Byte-identity (FR-018, SC-007)

Only the `init)` branch, the usage line and the header comment change. For every other command the
`StubDocker` argv and the printed lines stay byte-identical (existing CLI tests, unchanged).
