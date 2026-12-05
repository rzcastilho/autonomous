# Quickstart: validate the fixture target image (056)

Contracts: [runtime-check](contracts/runtime-check.md),
[workflow-images](contracts/workflow-images.md). Fixture: [data-model](data-model.md).

## Prerequisites

- Docker with the `default` builder, Python ≥ 3.11, `mise` (for the Elixir suite).
- A local release image: `docker buildx bake -f docker-bake.hcl release --load`
  (tags `autonomous-release:ci`).

## 1. Default suite (hermetic)

```bash
mise exec -- mix test test/autonomous/ci_fixture_guard_test.exs \
  test/autonomous/ci_workflow_guard_test.exs test/autonomous/image_runtime_check_cli_test.exs
```

Expect: all pass. The fixture validates; it enables `web`/`desktop`/`docker`; its Playwright
version equals the `Dockerfile` pin; the workflow validates before the first build; fixture
steps are in `images` only; the new subcommands report usage and failures correctly.

## 2. Validation catches a bad fixture

```bash
python3 -I scripts/target_file.py check --repo "$PWD/test/fixtures/ci_target" --print-capabilities
# → web=1.49.1 desktop=1 android=0 docker=1   (exit 0)
```

Add `bogus = 1` under `[image]` and rerun: exit 2, the violation names `image.bogus`, no
docker call. Revert.

## 3. Build and check locally, as CI does

```bash
c=scripts/ci/image-runtime-check.sh
BUILDX_BUILDER=default $c build fixture "$PWD/test/fixtures/ci_target" autonomous-release:ci
$c start fixture && $c entrypoint fixture
for s in browsers display viewer docker; do $c $s fixture; done
$c manager fixture fixture-tool
$c package fixture jq
$c stop fixture
```

Expect: one `ok … fixture (1003:1004): …` line per step (browsers prints three), then
`docker image ls --filter label=dev.autonomous.segment=ci-fixture-local-0` is empty.

## 4. Negative proofs (by hand, on a throwaway branch)

| Break | Expected |
|---|---|
| `scripts/capabilities/web.sh`: `playwright install` → `playwright install no-such-browser` | `build fixture` FAIL; stderr names `capability: web …` and shows the last 40 lines |
| remove `bin/fixture-tool` from the fixture | validation step fails naming `image.manager[1].files[1]` |
| change the manager `run` to `install -m 0700 …` | build fails at `permissions check` or `manager fixture` FAIL `not executable by 1003:1004` |
| drop `apt = ["jq"]` | `package fixture jq` FAIL |
| `scripts/capabilities/docker.sh`: skip the buildx download | `docker fixture` FAIL naming `buildx` |
| set the fixture Playwright to `1.49.0` | `ci_fixture_guard_test` fails naming `1.49.0` and `1.49.1` |

Revert each break.

## 5. In CI

Open a PR. In the `images` job, `Validate fixture target file` runs before the bake step,
and the fixture block reports `ok` for build, browsers (3), display, viewer, manager,
package and docker. On `main`, compare the registry package versions before and after:
only `publish`'s usual tags appear, and no `autonomous-target-*` package exists. Record the
cold-cache `images` duration in the PR (SC-007).
