# Quickstart: validate feature 073

## Prerequisites

- Host toolchain trusted (`mise trust mise.toml`), Python >= 3.11.
- For the manual image checks: Docker, a built or published minimal base.

## 1. Unit suite (hermetic, StubDocker)

```bash
mise exec -- mix test test/autonomous/target_image_py_test.exs
```

Expected:
- "full file follows the normative order": `ENV MISE_DATA_DIR`, `ENV PATH="/opt/mise/shims:/opt/mise/bin:${PATH}"`
  now appear **before** `curl -fsSL https://mise.run | sh` and `mise install`.
- Step-table test: BuildKit labels/ordinals unchanged.
- New tests (see `contracts/target-image-order.md` rules):
  - final `ENV` sequence for a two-manager + setup fixture equals the pre-073 sequence (I1);
  - a manager without `env`/`path` emits no `ENV` (I2);
  - each manager's `ENV` lines sit between the previous manager's last `run` and its own first `install` (I3);
  - `inputs["generator"] == 2`; a `G = 1` image of the same file is not reused, start line
    `building (changed: image recipe)`.

Also run `test/autonomous/container_target_image_cli_test.exs` and the init tests
(`test/autonomous/init/*_test.exs`, `target_init_py_test.exs`): no behavioural change expected.

## 2. Real build: self-installing manager (FR-011, SC-001)

Fixture `.autonomous.toml` in a scratch git repo:

```toml
version = 1
[image]
[[image.manager]]
name = "selfinst"
install = ["mkdir -p /opt/selfinst/bin && printf '#!/bin/sh\\nmkdir -p \"$SELF_DATA\" && touch \"$SELF_DATA/ok\"\\n' > /opt/selfinst/bin/selftool && chmod 0755 /opt/selfinst/bin/selftool"]
run = ["selftool"]
path = ["/opt/selfinst/bin"]
env = { SELF_DATA = "/opt/selfinst/data" }
```

```bash
python3 scripts/target_image.py ensure --repo <scratch> --segment t073 --base autonomous-release:local --state-root ~/.autonomous
docker run --rm <tag> test -f /opt/selfinst/data/ok
```

Expected: build exits 0 (no 84), file exists under `/opt/selfinst/data`, not under `/opt/autonomous/home`.
Before 073 the same file fails `selftool: not found` (exit 127 → 84).

## 3. One-time rebuild (SC-003)

On a target with an image built before upgrade: `scripts/autonomous console --target <repo>` →
`building (changed: image recipe)`; stop; start again → `image … reused`.

## 4. Original target (SC-001, SC-004)

`agentic-crypto-trader` with `run = ["mise install"]` (workaround removed):
`scripts/autonomous release --published edge --target <repo>` builds; inside the container
`ls $MISE_DATA_DIR/installs` lists the toolchains.

## 5. CI fixture

`scripts/ci/image-runtime-check.sh build fixture test/fixtures/ci_target <base>` still passes
(`manager fixture-tool`, `package jq`).

## Validation results (2026-12-20)

Real builds on `ghcr.io/rzcastilho/autonomous-release:edge`, scratch copies, `target_image.py ensure`
(no console or release container started; the target repository was not edited).

- §3 upgrade path (small manager fixture): pre-073 script `building (first image of this segment)`; new
  script `building (changed: image recipe)`, old image removed; next run `reused`.
- §4 `agentic-crypto-trader` with `run = ["mise install"]`: pre-073 script fails `/bin/sh: 1: mise: not
  found` (exit 127, build exit 84); new script builds. `rust` 1.100.1, `cargo-nextest` and `cargo-deny`
  are under `/opt/mise` and `/opt/rustup`; the build HOME holds only mise's download cache and state.
- §5 CI fixture: not built locally; `ci_fixture_guard_test` passes, the real build runs in the CI `images`
  job.
- Fixtures: generator 2 also changed the two golden image tags
  (`test/fixtures/capabilities/golden_tag.json`, `test/fixtures/golden_065/image_tag.txt`), re-recorded.
