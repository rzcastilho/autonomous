# Quickstart: validating 049 CI/CD

Prereqs: push access to `rzcastilho/autonomous`; a maintainer has set the required
checks (`compile`, `format`, `test`, `images`) on `main`, granted the repository
Admin on both GHCR packages (retention), and confirmed both packages are private.
Contracts: [workflows](contracts/workflows.md), [runtime check](contracts/runtime-check.md),
[wrapper](contracts/wrapper-published.md). Entities: [data-model](data-model.md).

## 0. Local, hermetic (every contributor)

```bash
mise exec -- mix test test/autonomous/ci_workflow_guard_test.exs \
  test/autonomous/ci_bake_guard_test.exs test/autonomous/ci_registry_py_test.exs \
  test/autonomous/container_published_cli_test.exs \
  test/autonomous/image_runtime_check_cli_test.exs
mise exec -- mix test          # full default suite still green
```

## 1. US1 — gates on a pull request

| Push to a PR branch | Expected |
|---|---|
| an unused variable in `lib/` | `compile` fails naming the warning; others run |
| a mis-indented `lib/` file | `format` fails naming the file |
| `assert false` in a test | `test` fails with the test's file:line |
| a second commit while checks run | first run shows `cancelled` |
| any of the above fixed | all four checks green; merge enabled |

Check the run log: no `--include`, no `integration`/`census` tests, no
`ANTHROPIC_*` variable.

## 2. US2 — image build and runtime check

1. PR touching only `docs/`: `images` still runs and passes; steps `prepare`,
   `start`, `entrypoint`, `browsers` (3 lines), `display`, `viewer` visible per image.
2. PR adding `nonexistent-pkg` to the desktop `apt-get install` line: `images`
   fails at build.
3. PR breaking `container-entrypoint.sh` step 6 (e.g. wrong Xvfb flag): `images`
   fails at `display`/`viewer`, naming the step.
4. Re-run with no change: `images` noticeably faster (cache hits in the build log).
5. After 1–4: `ghcr.io/rzcastilho/*` has no new tag.

## 3. US3 — publish

1. Merge a PR to `main`. `publish` runs after the four gates; summary lists
   `autonomous-release` and `autonomous-engine` with `sha-<12>` published and
   `edge` moved. No `autonomous-dev` package exists.
2. `docker buildx imagetools inspect ghcr.io/rzcastilho/autonomous-release:edge`
   and `docker inspect` after pull: labels `version=edge`, `revision=<merge SHA>`,
   `source`, `created`, `dev.autonomous.uid=1000`.
3. Set `mix.exs` version to `0.2.0`, merge, tag `v0.2.0`, push the tag. `publish`
   pushes `0.2.0`, keeps the existing `sha-…` (same revision), moves `latest`.
4. Push tag `v0.2.1` on a commit whose `mix.exs` says `0.2.0`: `publish` fails
   before build, nothing pushed.
5. Delete and re-push tag `v0.2.0`: `publish` refuses (`0.2.0` exists), `latest`
   unchanged.
6. In the published release image: `ls /opt/ms-playwright`, `command -v Xvfb
   websockify docker` all present.

## 4. US4 — run a published image (host UID/GID 1000:1000, no local images)

```bash
docker image rm autonomous-dev:local autonomous-release:local autonomous-engine:local 2>/dev/null
docker login ghcr.io
scripts/autonomous release --target ../ledgerlite --published edge --viewer
scripts/autonomous port   --target ../ledgerlite     # console address
scripts/autonomous viewer --target ../ledgerlite     # vnc.html address
scripts/autonomous stop   --target ../ledgerlite
scripts/autonomous release --target ../ledgerlite --published edge --docker   # engine image pulled too
```

Refusals (nothing created — `docker ps -a`, `docker volume ls` unchanged):

| Command | Exit |
|---|---|
| `scripts/autonomous console --target ../ledgerlite --published edge` | 79 |
| `... release --published edge --android` | 79 |
| `... release --published 9.9.9` | 81 |
| `... release --published edge` after `docker logout ghcr.io` | 82 |
| `... release --published edge` as a UID ≠ 1000 user | 80 |
| `... release --published v1` | 2 |

Without `--published`, `release`/`shell`/`console` behave exactly as before.
SC-008: run `scripts/container-smoke.sh` release-shaped checks against the
published instance.

## 5. Retention

`Actions → retention → Run workflow` with `dry_run: true`: report lists
`delete` only for `sha-…`-only versions older than 30 days; every `X.Y.Z`,
`edge`, `latest` version is `protected`. Run with `dry_run: false`; re-run: no
eligible version remains.
