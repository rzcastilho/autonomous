# Contract: CI build definition (`docker-bake.hcl`)

Supersedes the "published flavor" part of `specs/049-ci-cd-pipeline/contracts/workflows.md`.

## Shape after this slice

```hcl
target "_published" {
  context    = "."
  dockerfile = "Dockerfile"
  args = {
    UID = "1000"
    GID = "1000"
  }
  labels = {
    "org.opencontainers.image.version"  = VERSION
    "org.opencontainers.image.revision" = REVISION
    "org.opencontainers.image.source"   = SOURCE
    "org.opencontainers.image.created"  = CREATED
    "dev.autonomous.uid"                = "1000"
    "dev.autonomous.gid"                = "1000"
    "dev.autonomous.identity"           = "any"
  }
}
```

`dev`, `release`, `engine` inherit it; group `ci` = `["dev", "release", "engine"]`.

## Invariants (guarded by `ci_bake_guard_test`)

1. The `args` block holds exactly `UID` and `GID`, both `"1000"`.
2. No non-comment line names `WITH_WEB`, `WITH_DESKTOP`, `WITH_DOCKER`, `WITH_ANDROID`,
   `EXTRA_APT_PACKAGES`, `WITH_AGENT_ROOT`, `PLAYWRIGHT_VERSION` or `DOCKER_VERSION`.
3. No non-comment line names `dev.autonomous.variants`.
4. Labels OCI ×4, `dev.autonomous.uid`, `dev.autonomous.gid`, `dev.autonomous.identity=any` are
   present.
5. Every target value is a Dockerfile stage; every arg is a Dockerfile `ARG` (unchanged tests).

## Untouched

`Dockerfile` (every `WITH_*` stage and block stays, FR-013), `compose.yaml` build args,
`scripts/autonomous build` flags. The wrapper never reads `dev.autonomous.variants` (it reads
only `dev.autonomous.identity`), so pre-057 published images still start.
