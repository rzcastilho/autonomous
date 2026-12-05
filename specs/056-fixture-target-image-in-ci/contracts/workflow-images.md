# Contract: `images` job additions in `.github/workflows/ci.yml` (056)

Extends `specs/049-ci-cd-pipeline/contracts/workflows.md`. Every existing step keeps its
name, command and position relative to the other existing steps. `publish`, `compile`,
`format`, `test` and `retention.yml` are unchanged.

## New steps, in order

| Position | Name | Run | Notes |
|---|---|---|---|
| right after `actions/checkout`, before `Free disk space` | `Validate fixture target file` | `python3 -I scripts/target_file.py check --repo "$GITHUB_WORKSPACE/test/fixtures/ci_target" --print-capabilities` | runs before any image build (FR-005); a violation exits 2 with every key listed |
| after `Runtime check release-any - stop` | `Fixture target image - build` | `scripts/ci/image-runtime-check.sh build fixture "$GITHUB_WORKSPACE/test/fixtures/ci_target" autonomous-release:ci` | `env: BUILDX_BUILDER: default` (research R2) |
| next | `Runtime check fixture - start` | `scripts/ci/image-runtime-check.sh start fixture` | |
| next | `Runtime check fixture - entrypoint` | `… entrypoint fixture` | readiness wait (FR-010) |
| next | `Runtime check fixture - browsers` | `… browsers fixture` | |
| next | `Runtime check fixture - display` | `… display fixture` | |
| next | `Runtime check fixture - viewer` | `… viewer fixture` | |
| next | `Runtime check fixture - manager` | `… manager fixture fixture-tool` | |
| next | `Runtime check fixture - package` | `… package fixture jq` | |
| next | `Runtime check fixture - docker` | `… docker fixture` | |
| last | `Runtime check fixture - stop` | `… stop fixture` | `if: always()` |

Without `if:`, a failed build skips every later fixture step (scenario US1-3); `stop`
still runs.

## Invariants (guarded by `ci_workflow_guard_test`)

- The validation step's offset in the `images` body is lower than the offset of
  `docker buildx bake` and of `build fixture`.
- Every fixture step above exists with exactly that name and run line.
- `if: always()` appears only on steps named `… - stop` that call
  `image-runtime-check.sh stop` (existing rule, now also for `fixture`).
- No line of the `publish` job, and no other workflow, contains `fixture`, `ci_target`
  or `autonomous-target-`.
- `images` still has no `docker login`, `--push`, `push: true`, `packages: write`;
  every `--network` value in `ci.yml` is `none`; every `uses:` is GitHub-owned and
  SHA-pinned; no `pull_request_target`; no secret other than `GITHUB_TOKEN`.
- `publish` keeps `needs: [compile, format, test, images]`.
- The tool and package arguments equal the fixture file's manager tool name and its
  single `apt` entry (cross-checked against the fixture).
