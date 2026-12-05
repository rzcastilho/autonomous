# Contract: `scripts/autonomous release --published <ref>`

Extends `specs/031-containerized-runtime/contracts/wrapper-cli.md`. Without
`--published`, every command's docker argv and output are byte-identical to
today (FR-023; asserted against `StubDocker`).

## Synopsis

```text
scripts/autonomous release --target <repo> --published <ref>
    [--port <n>] [--with-login] [--docker] [--viewer] [--no-ssh-agent]
```

`<ref>`: `X.Y.Z` | `edge` | `latest` | `sha-<12 hex>`.
Registry prefix: `AUTONOMOUS_REGISTRY` (default `ghcr.io/rzcastilho`).

## Order of checks (before any container, network or volume)

> **Superseded by feature 050** (`specs/050-published-runtime-uid/`): published images now run under any non-root host UID/GID; only a root host, or a pre-050 reference off 1000:1000, is refused (exit 80).
>
> Steps 4 and 6 and exit 80 below describe feature 049; see `specs/050-published-runtime-uid/contracts/wrapper-published.md`.

1. Parse. `--published` on a command other than `release` → **79**:
   `--published works only with release: shell and console compile this checkout with its own pinned toolchain and need a local build (scripts/autonomous build)`.
2. With `--published`: `--android`, `--apt`, `--agent-root` → **79**:
   `<option> is a build-time option and is not in published images; build locally (scripts/autonomous build <option>)`.
   (`--apt`/`--agent-root` without `--published` on `release` keep today's exit 2.)
3. Grammar of `<ref>` → **2** on mismatch.
4. Host identity: `id -u`/`id -g` must equal `1000`/`1000` → **80**:
   `published images run as 1000:1000; this host is <uid>:<gid>. Build locally: scripts/autonomous build --release`.
5. `docker pull <registry>/autonomous-release:<ref>`; with `--docker` also
   `.../autonomous-engine:<ref>`. stderr classification:
   `manifest unknown|not found` → **81** `published image <full ref> not found`;
   `denied|unauthorized|forbidden` → **82** `registry denied access to <full ref>; log in with: docker login ghcr.io`.
   Any other pull failure → **1** with the docker message.
6. `docker image inspect` labels `dev.autonomous.uid`/`gid` = `1000` → else **80**.
7. With `--docker`: the agent-image docker-client probe runs against the pulled
   release image; the engine image check uses the pulled engine reference.

Then the normal `release` sequence (identity lookup, volumes, port, engine,
`up -d --no-build --pull never`, wait for console) with compose files
`compose.yaml [+ existing overlays] + compose.published.yaml
[+ compose.published-engine.yaml when --docker]`.

On console ready: write `$HOME/.autonomous/published-release` (atomic) with the
full release reference; print `image    <full ref>` in the summary.

## New compose overlays

`compose.published.yaml`:

```yaml
services:
  release:
    image: "${AUTONOMOUS_RELEASE_IMAGE}"
    pull_policy: never
    environment:
      AUTONOMOUS_IMAGE: "${AUTONOMOUS_RELEASE_IMAGE}"
```

`compose.published-engine.yaml` (added only with `--docker`, after
`compose.engine.yaml`):

```yaml
services:
  engine:
    image: "${AUTONOMOUS_ENGINE_IMAGE}"
    pull_policy: never
```

## Identity image for `stop`, `port`, `viewer`, `remote`

`identity_image` picks the first present: `autonomous-dev:local` (service `dev`),
`autonomous-release:local` (service `release`), the reference in
`$HOME/.autonomous/published-release` (service `release` + published overlay).
None present → **5** (today's message). With a local dev image present the argv is
unchanged.

## Exit codes (header updated)

| Code | Meaning |
|---|---|
| 79 | published selection not allowed with this command or option |
| 80 | host UID/GID (or image labels) not 1000:1000 |
| 81 | published image not found |
| 82 | registry denied access |

Existing codes (2, 3, 4, 5, 75, 76, 77, 78) unchanged.

## Credentials

The wrapper never reads, writes, mounts or passes registry credentials; `docker
pull` uses the operator's own `docker login` (FR-026).
