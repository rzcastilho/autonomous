# Contract: workflow changes (`.github/workflows/ci.yml`)

## `images` job

Removed steps:

- `Runtime check dev - browsers|display|viewer`
- `Runtime check release - browsers|display|viewer`
- `Runtime check release-any - browsers|display|viewer`

Added steps (after the matching `entrypoint` step, before `identity`):

```yaml
      - name: Runtime check release - minimal
        run: scripts/ci/image-runtime-check.sh minimal release
      - name: Runtime check release-any - minimal
        run: scripts/ci/image-runtime-check.sh minimal release-any
```

Unchanged: validation of the fixture file, build via `docker buildx bake -f docker-bake.hcl ci
--load`, `prepare`/`start`/`entrypoint`/`identity`/`worktree`/`stop` for `dev`, `release`,
`release-any`, and every fixture step (spec 056).

## `publish` job

Removed: `Runtime check release - browsers|display|viewer`, and the whole step
`Report published and local-only variants`.

Added after `Runtime check release - entrypoint`:

```yaml
      - name: Runtime check release - minimal
        run: scripts/ci/image-runtime-check.sh minimal release
```

Unchanged: tag computation, version check, `bake release engine`, login, `start`, `entrypoint`,
always-run `stop`, `Publish images` (its `### Published images` table carries each image's
size), permissions, `needs`.

## Invariants (guarded by `ci_workflow_guard_test`)

1. `image-runtime-check.sh browsers|display|viewer <kind>` appears only with `<kind>` = `fixture`
   (every job).
2. `image-runtime-check.sh minimal release` appears in `images` and `publish`;
   `minimal release-any` in `images`; `minimal` with any other kind appears nowhere.
3. No step named `Report published and local-only variants`; no workflow line contains
   `Image variants`, `local-only` or `web, desktop, docker`.
4. `dev` still has `prepare start entrypoint identity worktree` and an always-run `stop`;
   `release` and `release-any` still have `start entrypoint identity worktree` and always-run
   `stop` (unchanged assertions, minus the three removed steps).
5. Existing CI rules hold: GitHub-owned SHA-pinned actions, `GITHUB_TOKEN` only,
   `packages: write` only in `publish`, no `pull_request_target`.
