# Quickstart: validate the declared environment group

## Prerequisites

- Branch `054-declared-environment-in-console` (stacked on 053), `mise trust mise.toml` done.
- For §3–§5: host Docker Engine + Compose v2, the dev or release image built
  (`scripts/autonomous build`), python ≥ 3.11 on the host.
- A scratch target repo with a committed `.autonomous.toml`, Spec Kit skills, a
  constitution and a push remote (as for 053's smoke).

## 1. Hermetic suite

```bash
mise exec -- mix format --check-formatted
mise exec -- mix compile          # warnings_as_errors
mise exec -- mix test test/autonomous/declared_environment_test.exs \
  test/autonomous/web/declared_environment_view_test.exs \
  test/autonomous/web/config_live_declared_env_test.exs \
  test/autonomous/publish_env_capture_test.exs \
  test/autonomous/session_env_inheritance_test.exs \
  test/autonomous/target_image_py_test.exs \
  test/autonomous/container_target_image_cli_test.exs \
  test/autonomous/design_contract_test.exs
mise exec -- mix test             # full suite
```

Expected: all pass. Coverage of decoder/view cases: see
[contracts/declared-environment.md](contracts/declared-environment.md) (reason table) and
[data-model.md](data-model.md) (view rules).

## 2. Producer by hand (no container)

With a built base image `B` and the scratch target `R`:

```bash
python3 scripts/target_image.py ensure --repo "$R" --segment demo --base "$B" \
  --state-root ~/.autonomous --declared-out /tmp/declared.json
```

Expected: stdout is the tag; `/tmp/declared.json` is mode 0600, its `tag` equals
stdout, it contains no `install`/`run`/`setup` text, and `setup_count` equals the
number of `[image] setup` entries.

## 3. US1 — page shows the start configuration

`.autonomous.toml` in `R`:

```toml
version = 1
[image]
apt = ["jq", "ripgrep"]
setup = ["true", "true"]
[[image.manager]]
name = "mise"
install = ["curl -fsSL https://mise.run | sh"]
run = ["mise install"]
files = ["mise.toml"]
path = ["/opt/autonomous/home/.local/share/mise/shims"]
env = { MISE_DATA_DIR = "/opt/autonomous/home/.local/share/mise" }
```

```bash
scripts/autonomous console --target "$R"
```

Open Configuration. Expected: the "declared environment" group shows the tag the
start printed (`image    autonomous-target-…`), `jq`, `ripgrep`, manager `mise` with
`mise.toml`, the shims dir, `MISE_DATA_DIR=…`, and `setup steps 2`.
Repeat with only `version = 1`: tag, `no packages declared`, `no managers declared`,
`setup steps 0`.

## 4. US2 + FR-007 — degraded starts and no session leak

- Dev shape without the wrapper: `mise exec -- iex -S mix phx.server` on the host
  (variable unset). Configuration loads; group says
  `declared environment unavailable: AUTONOMOUS_DECLARED_ENV is not set`. Every
  other page loads.
- Same with `AUTONOMOUS_DECLARED_ENV='{not json'` and with
  `AUTONOMOUS_DECLARED_ENV='{"version":2}'`: group unavailable with the matching
  reason; page loads.
- In a wrapper-started instance: `scripts/autonomous rpc --target "$R"
  'System.get_env("AUTONOMOUS_DECLARED_ENV")'` returns `nil`, and
  `'Application.get_env(:autonomous, :declared_environment) |> is_binary()'`
  returns `true`. Add a manager `env` value containing `$HOME` and confirm it is
  shown literally on the page (no Compose interpolation).

## 5. US3 — fixed for the container's life

With the instance from §3 running: add `"tree"` to `apt` in `R`'s
`.autonomous.toml`, reload Configuration — group unchanged. `scripts/autonomous stop
--target "$R"`, start again — `tree` listed and a new tag shown.

`scripts/container-smoke.sh target-image` automates §3–§5 on a real engine.
