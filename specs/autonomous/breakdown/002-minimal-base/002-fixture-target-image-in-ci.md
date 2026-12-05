# 002-minimal-base / 002 — Fixture target image in CI

**Source:** [§ 3.2 CI and publishing](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#32-ci-and-publishing)

**Prerequisites:** 002-minimal-base/001-capabilities-in-target-image.md

## Prompt

> A change to the base image or to a capability recipe that breaks target image builds is caught in the orchestrator's CI, before any operator hits it on a real target.
>
> The repository commits one fixture `.autonomous.toml` that turns on every capability (`web` with a pinned Playwright version, `desktop`, `docker`; `android` only if the runner can build it within the job's limits) and declares one toolchain manager with a small manager file, one system package and one setup step. The `images` job of `.github/workflows/ci.yml` builds a target image from that fixture on top of the release image it has just built, using the same generation path the wrapper uses for a real target, and pushes nothing. The existing runtime checks `browsers`, `display` and `viewer` of `scripts/ci/image-runtime-check.sh` run against the fixture target image in addition to wherever they run today. Two new checks run against it as well: the manager's tool executes under a non-default UID/GID (the identity the `release-any` check already uses), and the declared system package is installed. The job stays within the pipeline rules already in force: only GitHub-owned actions pinned by SHA, no secret beyond `GITHUB_TOKEN`, `packages: write` only in `publish`.
>
> Acceptance scenarios: when a recipe change makes browser installation fail, the `images` job fails at the fixture build and names the failing step. When a base image change removes something a recipe depends on, the fixture build or its runtime check fails. When the fixture file is invalid under the schema, the job fails at validation, before any build. When the pipeline succeeds on `main`, no fixture image appears in the registry.

## Scope boundary

The published base image is unchanged by this slice; the checks are added, not moved.

## Open questions

- Whether the Android capability can be built on the hosted runner (size and time); if not, it is checked by the local smoke script only.
