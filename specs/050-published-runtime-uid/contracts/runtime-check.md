# Contract: `scripts/ci/image-runtime-check.sh` (amended)

Extends `specs/049-ci-cd-pipeline/contracts/runtime-check.md`. Unchanged: POSIX
`sh`, one subcommand per reported step, state under
`${RUNNER_TEMP:-/tmp}/autonomous-runtime-check/<kind>/`, `ok`/`FAIL` lines,
exit 0/1, the forbidden list.

## Kinds

| Kind | Image argument | Identity (`--user`, fixture owner) |
|---|---|---|
| `dev` | dev | `1000:1000` |
| `release` | release | `1000:1000` |
| `release-any` (new) | release | `AUTONOMOUS_CHECK_ANY_IDENTITY`, default `1003:1004`; must be non-root and not `1000:1000` (else `FAIL start`) |

`start release-any <image>` = `start release` with the kind's identity. Every
output line carries `<kind> (<uid>:<gid>)`.

## New subcommands (any kind, `--network none` inherited from `start`)

| Subcommand | Does |
|---|---|
| `identity <kind>` | `docker exec` the probes of `contracts/image-identity.md` (id, getent, HOME writable, node, python, `ssh -G`, `git var`); one `ok`/`FAIL` line per probe |
| `worktree <kind>` | `docker exec`: in `<fixture>/repo`, `git worktree add -b ci/check <fixture>/root/wt`, write and commit a file (`-c user.name=ci -c user.email=ci@example.invalid`), `git worktree remove <fixture>/root/wt` (the branch is kept as evidence); then on the host: `stat -c %u:%g` of `<fixture>/repo/.git/refs/heads/ci/check` and of the instance record (`instance.json`, found under `<fixture>/root`) equals the kind's identity. Any git stderr containing `unsafe repository`, `dubious ownership` or `unable to look up current user` fails the step. |

## Workflow order (`ci.yml`, `images` job)

```text
dev:          prepare, start, entrypoint, browsers, display, viewer, identity, worktree, stop
release:      start release, start release-any,
              entrypoint/browsers/display/viewer/identity/worktree  release,
              entrypoint/browsers/display/viewer/identity/worktree  release-any,
              stop release (always), stop release-any (always)
```

Step names: `Runtime check <kind> - <step>`. `stop` keeps `if: always()`.

## Guard (`image_runtime_check_cli_test`)

Adds: `release-any` uses no `--network` other than `none`, no forbidden mount or
env; a `release-any` identity of `0:*`, `*:0` or `1000:1000` fails at `start`;
`ci.yml` runs every release step for both kinds.
