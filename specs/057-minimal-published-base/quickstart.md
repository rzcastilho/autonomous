# Quickstart: validate the minimal published base

Prerequisites: Docker with buildx, `mise` trusted, Python ≥ 3.11 (for the fixture build). Run
from the repository root on branch `057-minimal-published-base`.

## 1. Default suite (hermetic guards)

```bash
mise exec -- mix test test/autonomous/ci_bake_guard_test.exs \
  test/autonomous/ci_workflow_guard_test.exs \
  test/autonomous/image_runtime_check_cli_test.exs
mise exec -- mix test
```

Expected: all pass. The bake guard proves contracts/build-definition.md invariants; the workflow
guard proves contracts/workflow.md invariants; the CLI test proves contracts/runtime-check.md.

## 2. Build what CI builds

```bash
docker buildx bake -f docker-bake.hcl ci --load
docker image inspect autonomous-release:ci -f '{{json .Config.Labels}}'
```

Expected: no `dev.autonomous.variants` key; `dev.autonomous.identity` = `any`.

## 3. Runtime check on the release image (US1, US3)

```bash
s=scripts/ci/image-runtime-check.sh
$s start release autonomous-release:ci && $s start release-any autonomous-release:ci
for k in release release-any; do
  $s entrypoint $k && $s minimal $k && $s identity $k && $s worktree $k
done
$s stop release; $s stop release-any
```

Expected: every line `ok`; `minimal` prints 8 `ok` lines per kind (SC-001, FR-001..FR-003).
Negative probe: `$s browsers release` now fails (no Playwright) — that step is fixture-only.

## 4. Fixture target on the new base (US2)

```bash
$s build fixture "$PWD/test/fixtures/ci_target" autonomous-release:ci
$s start fixture
for step in entrypoint browsers display viewer; do $s $step fixture; done
$s manager fixture fixture-tool; $s package fixture jq; $s docker fixture
$s stop fixture
```

Expected: all `ok` — the capabilities arrive only through the fixture's `.autonomous.toml`.

## 5. Publish summary (US4) — on the next push to `main`

Read the `publish` job summary. Expected: the `### Published images` table lists
`autonomous-release` and `autonomous-engine` with a `size` column; no "Image variants" section.
Compare the release size with the previous run's (SC-003).

## 6. Documentation (US5)

`docs/container.md` *Published images* names `web`, `desktop`, `docker`, the
`[image.capabilities]` table and `.autonomous.toml`; neither it nor `docs/runbook.md` lists
`web,desktop,docker` as the published flavor:

```bash
grep -n 'web,desktop,docker' docs/container.md docs/runbook.md   # expect no output
```
