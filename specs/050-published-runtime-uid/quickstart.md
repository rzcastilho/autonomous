# Quickstart: validate published images under any host identity

Contracts: `contracts/wrapper-published.md`, `contracts/image-identity.md`,
`contracts/runtime-check.md`. Entities: `data-model.md`.

## 1. Hermetic suite (host, no Docker needed)

```bash
mise exec -- mix test test/autonomous/container_published_cli_test.exs \
  test/autonomous/image_runtime_check_cli_test.exs \
  test/autonomous/ci_bake_guard_test.exs test/autonomous/ci_workflow_guard_test.exs
mise exec -- mix test
```

Expected: every case of the table in `contracts/wrapper-published.md` passes;
the existing argv baselines (no `--published`) are unchanged (SC-007).

## 2. Runtime check locally under a non-1000 identity (Docker)

```bash
docker buildx bake -f docker-bake.hcl release --load
scripts/ci/image-runtime-check.sh start release autonomous-release:ci
scripts/ci/image-runtime-check.sh start release-any autonomous-release:ci
for step in entrypoint browsers display viewer identity worktree; do
  scripts/ci/image-runtime-check.sh "$step" release
  scripts/ci/image-runtime-check.sh "$step" release-any
done
scripts/ci/image-runtime-check.sh stop release
scripts/ci/image-runtime-check.sh stop release-any
```

Expected: every line `ok … release-any (1003:1004)`; the `worktree` step reports
host ownership `1003:1004` (SC-002, SC-003, SC-004).

Negative proof (SC-005): temporarily drop `chmod 1777 /home/autonomous` from the
Dockerfile, rebuild, rerun `release-any`: `entrypoint` or `identity` prints
`FAIL … release-any (1003:1004)`. Restore.

## 3. End-to-end on a non-1000 host (manual, after publish)

As a host user that is not 1000:1000 (for example a second account, 1003:1003),
with no local `autonomous-*` images:

```bash
id -u; id -g                                   # not 1000 / not 0
scripts/autonomous release --target ~/code/sample --published edge --with-login
```

Expected: no exit 80; the image is pulled; the console answers (SC-001). Start a
single-spec run, then on the host:

```bash
find ~/code/sample ~/.autonomous -newer /tmp/start-marker ! -user "$(id -u)"   # prints nothing
```

With `--docker` added: the sidecar log shows the daemon running as the operator's
UID (`docker top <engine>`), and a session's `docker run -v "$PWD":/w alpine touch /w/x`
leaves `x` owned by the operator.

## 4. Refusals (SC-006)

```bash
sudo -u root scripts/autonomous release --target ~/code/sample --published edge   # 80, root message, nothing pulled
scripts/autonomous release --target ~/code/sample --published 0.1.0                # on 1003: 80, pre-feature message
scripts/autonomous release --target ~/code/sample --published edge --apt jq        # 79, unchanged
docker ps -a --filter label=com.docker.compose.project; docker volume ls           # nothing new
```

## 5. Budget (SC-008)

On the pull request: release image size (`docker image inspect --format
'{{.Size}}' autonomous-release:ci`, MiB) ≤ 3148 and warm `images` job duration
≤ 10m04s; post both numbers in the PR description.
