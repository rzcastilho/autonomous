# Contract: `scripts/ci/image-runtime-check.sh`, kind `fixture` (056)

Extends `specs/049-ci-cd-pipeline/contracts/runtime-check.md` and
`specs/050-published-runtime-uid/contracts/runtime-check.md`. Everything for kinds `dev`,
`release` and `release-any` is unchanged, byte for byte.

## Kind

`fixture`: the target image built from `test/fixtures/ci_target/` on top of the release
image. Identity `AUTONOMOUS_CHECK_ANY_IDENTITY` (default `1003:1004`), validated as for
`release-any` (numeric `<uid>:<gid>`, not root, not `1000:1000`). Every line carries
`fixture (<uid>:<gid>)`.

## Subcommands

| Subcommand | Kinds | Does | Network |
|---|---|---|---|
| `build fixture <dir> <base>` | fixture only | writes `segment`; runs `python3 -I scripts/target_image.py ensure --repo <abs dir> --segment <segment> --base <base> --state-root <state>/state`; on exit 0 writes the tag to `image` and prints `ok build fixture (…): image <tag>`; on non-zero passes the script's stderr through (failing step, last 40 lines, log path) and prints `FAIL build fixture (…): target image build failed (exit <n>)`, exit 1 | default (image build) |
| `start fixture` | fixture | fails `no fixture image recorded (run build first)` when `image` is absent; otherwise the `release` start: `docker run -d --name autonomous-ci-fixture --network none --hostname autonomous --user <id> --init --shm-size 1g`, fixture repo/root mounts, `AUTONOMOUS_REPO`, `AUTONOMOUS_ROOT`, `PHX_SERVER=true`, `AUTONOMOUS_DISPLAY_VIEWER=1`, `AUTONOMOUS_SERVICE=release`, `AUTONOMOUS_IMAGE=<tag>`, `AUTONOMOUS_SECRET_KEY_BASE=<random>`, command `release` | none |
| `entrypoint`, `browsers`, `display`, `viewer fixture` | all kinds | unchanged definitions | none |
| `manager fixture <tool>` | fixture only | under `dexec`, walk `$AUTONOMOUS_TARGET_PATH:$PATH` entry by entry: the first `<dir>/<tool>` with `[ -e ]` is the resolved path. None found ⇒ FAIL `<tool> not on the session PATH`. Found but `[ -x ]` false for the identity ⇒ FAIL `<tool> is not executable by <id>`. Otherwise run it; non-zero ⇒ FAIL `<tool> exited <n>`. ok names the resolved path. (`command -v` alone is not used: it skips non-executable files, so it cannot tell the first two causes apart.) | none |
| `package fixture <pkg>` | fixture only | `docker exec <c> dpkg-query -W -f='${Status}' <pkg>` contains `install ok installed`; FAIL `<pkg> is not installed` | none |
| `docker fixture` | fixture only | under `dexec`: `docker --version`, `docker compose version`, `docker buildx version`; one `ok docker fixture (…): <component> <first line>` per component, FAIL names the component and its first output line; exit 1 if any failed | none |
| `stop fixture` | fixture | last 30 log lines; `docker rm -f` the container; `docker image rm` every image labelled `dev.autonomous.kind=target-image` and `dev.autonomous.segment=<recorded segment>`; removes the state directory (via `sudo -n` when needed); always exit 0, also with no state at all | — |

`<tool>`, `<pkg>`: one word, `[A-Za-z0-9._+-]+`, else usage.

## Segment

`ci-fixture-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-0}`, recorded before the build so
`stop` can remove a partially built image set.

## Usage errors (exit 2, usage line on stderr)

- `build`, `manager`, `package`, `docker` with a kind other than `fixture`.
- `build fixture` without exactly `<dir> <base>`; `<dir>` without `.autonomous.toml`.
- `start fixture <image>` (fixture takes no image argument); `start fixture` is valid.
- `manager fixture` / `package fixture` without exactly one valid name.
- Unknown kind or subcommand (unchanged).

## Forbidden (unchanged, extended to the new subcommands)

No `--privileged`; no `-v` of `docker.sock`, `.claude`, `.ssh`, `gh`; no env named
`ANTHROPIC_*`, `CLAUDE_CODE_OAUTH_TOKEN`, `GH_TOKEN`, `GITHUB_TOKEN`, `SSH_AUTH_SOCK`; no
`--network` other than `none` on `start`; no `docker push`, `docker tag`, `docker login`.
