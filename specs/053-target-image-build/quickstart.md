# Quickstart: validate the target image build

## Hermetic (default suite)

```bash
mise exec -- mix test test/autonomous/target_image_py_test.exs \
  test/autonomous/container_target_image_cli_test.exs \
  test/autonomous/session_path_test.exs \
  test/autonomous/session_env_inheritance_test.exs
mise exec -- mix test     # full suite stays green
```

These cover the hash rules (US2, SC-004), the generated Dockerfile and context (US5,
SC-009), step lines and the failure block (US3), exit 84, the start order, cleanup
selection (US6), `stop --purge`, the commands that must not build (FR-026), and the
session `PATH` prefix (FR-011). They use a stub `docker`, so nothing is built.

## Real engine (by hand: `scripts/container-smoke.sh target-image`)

Prerequisites: `scripts/autonomous build --release`, plus a scratch target repository
(a git repository with a push remote, Spec Kit skills and a constitution, as in
`make_target`).

Fixture `.autonomous.toml`:

```toml
version = 1

[image]
apt = ["jq"]
setup = ["jq --version"]

[[image.manager]]
name = "mise"
install = ["curl -fsSL https://mise.run | MISE_INSTALL_PATH=/usr/local/bin/mise sh"]
files = ["mise.toml"]
run = [
  "mkdir -p /etc/mise && printf '[settings]\\ntrusted_config_paths = [\"/\"]\\n' > /etc/mise/config.toml",
  "MISE_DATA_DIR=/opt/toolchain/mise mise install",
]
path = ["/opt/toolchain/mise/shims"]
env = { MISE_GLOBAL_CONFIG_FILE = "/opt/autonomous/target/mise.toml", MISE_DATA_DIR = "/opt/toolchain/mise" }
```

with `mise.toml` = `[tools]\nnode = "20.18.1"`. Commit both.

> The fixture uses system-level trust and a data dir outside `/opt/mise`. Both are the
> target's own choices. The orchestrator knows no manager by name (research.md, Risks).
> Replace `MISE_DATA_DIR` with whatever variable your release of mise reads, if it differs.
> Fixture variables must pass the feature-041 reserved-variable rules.

| # | Action | Expected |
|---|---|---|
| 1 | `scripts/autonomous release --target $T` | `image … building (first image of this segment)`, one `step` line per step, then `built`; console ready |
| 2 | `docker compose -p autonomous-<seg> exec release node --version` | `v20.18.1`, no install (US1) |
| 3 | `scripts/autonomous rpc --target $T 'IO.puts System.get_env("PATH")'`, then build a phase request in the console | VM `PATH` starts with erts. The session launch env `PATH` starts with `/opt/toolchain/mise/shims` (FR-011) |
| 4 | `stop`, then `release` again | `image … reused`, no step lines (US2-1) |
| 5 | Add a comment and reorder keys in `.autonomous.toml`; start | same tag, `reused` (SC-004) |
| 6 | Change `node` to `20.18.0` in `mise.toml`; start | new tag, `changed: manager files`; old image removed after stop (US2-2, US6) |
| 7 | Add `setup = ["false"]`; start | exit **84**, `failed at step: setup: false`, 40-line tail, log path; `docker ps -a`, `docker network ls`, `docker volume ls` unchanged (US3) |
| 8 | Run as host UID 1003 with `--published <ref>`; `exec release node --version` | runs (US4, SC-006) |
| 9 | `setup = ["ls / /home; env"]`; read `build.log` | no target or state-root path, no `SSH_AUTH_SOCK`/`GH_*`/`GITHUB_TOKEN` (US5) |
| 10 | `stop --purge` | `autonomous-target-<seg>:… removed`; `docker image ls autonomous-target-<seg>` empty (US6-4) |
| 11 | Two terminals start the same target at once on a fresh change | one builds; the other prints the wait line, then `reused`, then exits 75 (FR-025) |
| 12 | Add `setup = ["mkdir -p /opt/toolchain/mise/shims && printf '#!/bin/sh\\nexit 1\\n' > /opt/toolchain/mise/shims/python3 && chmod 755 /opt/toolchain/mise/shims/python3"]`; start | console ready (entrypoint `python3` helpers use the base); a session's `python3` resolves to the shim (FR-011, `target_path_strip`) |
