# Contract: runtime check changes (`scripts/ci/image-runtime-check.sh`)

Extends `specs/049-ci-cd-pipeline/contracts/runtime-check.md` and spec 056's fixture contract.
All other subcommands are unchanged.

## `start <kind> …` (changed)

`-e AUTONOMOUS_DISPLAY_VIEWER=1` is passed **only** for kind `fixture`. For `dev`, `release` and
`release-any` the argv carries no `AUTONOMOUS_DISPLAY_VIEWER` and no `AUTONOMOUS_DISPLAY`.
Everything else in the argv (network none, `--user`, `--init`, `--shm-size 1g`, secret key base,
no checkout mount for release kinds) is unchanged.

Reason: the entrypoint refuses the display variables when `Xvfb` is missing (research R2).

## `minimal <kind>` (new)

```text
minimal release | minimal release-any
```

Any other kind, or a wrong argument count: usage line on stderr, exit 2.
Requires a running container (`require_running minimal <kind>`; same FAIL text as other steps).

Output: one line per group, in this order:

```text
ok|FAIL minimal <kind> (<uid>:<gid>): browsers <detail>
ok|FAIL minimal <kind> (<uid>:<gid>): container-client <detail>
ok|FAIL minimal <kind> (<uid>:<gid>): display <detail>
ok|FAIL minimal <kind> (<uid>:<gid>): android <detail>
ok|FAIL minimal <kind> (<uid>:<gid>): sudo <detail>
ok|FAIL minimal <kind> (<uid>:<gid>): toolchain <detail>
ok|FAIL minimal <kind> (<uid>:<gid>): env <detail>
ok|FAIL minimal <kind> (<uid>:<gid>): present <detail>
```

- An absence group prints `ok … none` or `FAIL … found: <space-separated paths or names>`.
- `env` reads the image config (`docker inspect`), prints the offending variable names on FAIL.
- `present` prints `FAIL … missing: <names>` on FAIL.
- Exit 0 when every group is `ok`, else 1. All groups always run (no early exit).

Group membership is in `research.md` R3; the step adds no network, mount or credential.

## Usage line

The usage text adds `minimal release|release-any`.

## Tests (`image_runtime_check_cli_test`, `StubDocker`)

- `start release|release-any|dev`: argv has no `AUTONOMOUS_DISPLAY_VIEWER`; `start fixture`: has it.
- `minimal release`: all-ok stub → 8 `ok` lines, exit 0; stub reporting a `docker` binary →
  `FAIL minimal release (1000:1000): container-client found: …`, exit 1, other groups still printed.
- `minimal release-any` label carries `1003:1004`.
- `minimal dev`, `minimal fixture`, `minimal` with no kind → exit 2.
- `minimal release` with no recorded container → `FAIL … no container recorded`.
