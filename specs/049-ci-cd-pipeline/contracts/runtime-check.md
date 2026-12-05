# Contract: `scripts/ci/image-runtime-check.sh`

> **Extended by feature 050** (`specs/050-published-runtime-uid/contracts/runtime-check.md`): kinds now include `release-any`, new `identity` and `worktree` subcommands, and every line carries `<kind> (<uid>:<gid>)`; the `FAIL <step>: <cause>` shape below is superseded.

POSIX `sh`. One subcommand per reported step; state (container name, fixture
paths) in `${RUNNER_TEMP:-/tmp}/autonomous-runtime-check/<kind>/`. Each subcommand
prints `ok <step> …` or `FAIL <step>: <cause>` and exits 0 / 1.

| Subcommand | Does | Network |
|---|---|---|
| `prepare dev <image>` | creates fixture; runs `<image> identity` with checkout at `/workspace` and named volumes `autonomous-ci-build`, `autonomous-ci-deps`, filling deps/_build | default (fetches Hex + Git deps) |
| `start dev <image>` | `docker run -d --network none --hostname autonomous --user 1000:1000 --init --shm-size 1g` + same mounts, env `AUTONOMOUS_REPO`, `AUTONOMOUS_ROOT`, `AUTONOMOUS_DISPLAY_VIEWER=1`, `AUTONOMOUS_SERVICE=dev`, command `console` | none |
| `start release <image>` | as above without `/workspace`/volumes; env adds `AUTONOMOUS_SECRET_KEY_BASE=<random 64 hex>`; command `release` | none |
| `entrypoint <kind>` | polls `docker exec … curl -sS -o /dev/null http://127.0.0.1:4000/` (any HTTP status = up) until `AUTONOMOUS_CHECK_TIMEOUT` (default 300 s); fails at once if the container exited, printing its exit code and last 30 log lines | none |
| `browsers <kind>` | `docker exec … node -e <script>`: for each of `chromium firefox webkit`, launch headless, `goto('data:text/html,<title>ok</title>')`, assert title `ok`; prints one line per browser | none |
| `display <kind>` | `docker exec … sh -c 'xdpyinfo -display :99 >/dev/null 2>&1 \|\| test -S /tmp/.X11-unix/X99'` | none |
| `viewer <kind>` | `docker exec … curl -fsS -o /dev/null http://127.0.0.1:6080/vnc.html` | none |
| `stop <kind>` | prints last 30 log lines, removes container (and dev volumes), removes fixture; always exit 0 | — |

Fixture: `<tmp>/repo` (`git init` + one empty commit with an inline identity),
`<tmp>/root`; both `chown 1000:1000` (via `sudo` when not already 1000), mounted
at the same absolute path inside and outside.

Forbidden (guarded by `image_runtime_check_cli_test.exs`): `--privileged`, any
`-v` of `docker.sock`, `.claude`, `.ssh`, `gh`; any env named `ANTHROPIC_*`,
`CLAUDE_CODE_OAUTH_TOKEN`, `GH_TOKEN`, `GITHUB_TOKEN`, `SSH_AUTH_SOCK`; any
`--network` other than `none` on `start`.

Workflow uses `if: always()` on `stop` only.
