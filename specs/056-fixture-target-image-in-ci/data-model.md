# Data model: Fixture target image in CI (056)

No store, schema or `lib/` change (schema stays v10). The entities are files and runner
state.

## Fixture target file — `test/fixtures/ci_target/.autonomous.toml`

```toml
version = 1

[image]
apt = ["jq"]
setup = ["jq --version && fixture-tool"]

[image.capabilities]
web = { playwright = "1.49.1" }
desktop = true
docker = true
android = false

[[image.manager]]
name = "fixture"
install = ["mkdir -p /opt/toolchain/fixture/bin"]
files = ["bin/fixture-tool"]
run = ["install -D -m 0755 bin/fixture-tool /opt/toolchain/fixture/bin/fixture-tool"]
path = ["/opt/toolchain/fixture/bin"]
```

Validation rules (enforced by `target_file.py check`, guarded by the default suite):

| Rule | Source |
|---|---|
| valid under schema `version = 1`, exit 0, no violation | FR-001, FR-019 |
| `web.playwright` equals `Dockerfile` `ARG PLAYWRIGHT_VERSION` | FR-004, research R7 |
| `desktop = true`, `docker = true`; `android` false or absent | FR-002, research R8 |
| exactly one `[[image.manager]]`, with `install` and `run` (both required by the validator), ≥ 1 `files` entry and ≥ 1 `path` entry | FR-003 |
| exactly one `apt` entry, exactly one `setup` entry | FR-003 |
| `--print-capabilities` prints `web=1.49.1 desktop=1 android=0 docker=1` | contract 055 |

## Fixture manager file — `test/fixtures/ci_target/bin/fixture-tool`

POSIX `sh`, mode 0755 in git, prints `fixture-tool 1` and exits 0. It is the manager's
only `files` entry, so its bytes are part of the image identity (`Plan.files` hash):
editing it changes the tag and forces a rebuild.

## Fixture target image

| Field | Value |
|---|---|
| repository | `autonomous-target-ci-fixture-<run id>-<attempt>` (`local-0` outside Actions) |
| tag | `<repository>:<hash16>` from `target_image.py` (unchanged formula) |
| base | `autonomous-release:ci`, built earlier in the same job |
| labels | the five `dev.autonomous.target.*` digests, `dev.autonomous.kind=target-image`, `dev.autonomous.segment=<segment>` |
| registry reference | none; never tagged for a registry, never pushed |
| lifetime | created by `build fixture`, removed by `stop fixture` (always runs) |

## Runtime-check state — `${RUNNER_TEMP:-/tmp}/autonomous-runtime-check/fixture/`

| Path | Written by | Read by |
|---|---|---|
| `image` | `build fixture` (tag on success only) | `start fixture`, `stop fixture` |
| `segment` | `build fixture` (before the build) | `stop fixture` |
| `state/` | `target_image.py` (lock, build log) | `build fixture` (log path in failure output) |
| `repo/`, `root/` | `start fixture` (the same check workspace the other kinds mount; not the fixture target) | the container |
| `container` | `start fixture` | every check, `stop fixture` |

State transitions for kind `fixture`:

```text
(none) --build ok--> built --start--> running --checks--> running --stop--> (none)
(none) --build FAIL--> failed --stop--> (none)      # no container, image never tagged
any    --stop--> (none)                              # safe with no state at all
```
