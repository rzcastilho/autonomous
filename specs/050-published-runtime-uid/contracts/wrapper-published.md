# Contract: `scripts/autonomous release --published <ref>` (any host identity)

Supersedes steps 4 and 6 and the exit-code-80 meaning of
`specs/049-ci-cd-pipeline/contracts/wrapper-published.md`. Everything else in that
contract (synopsis, steps 1–3, 5, 7, overlays, identity image, credentials) is
unchanged. Without `--published`, every command's docker argv and output stay
byte-identical (FR-012; asserted against `StubDocker`).

## Order of checks (before any container, network or volume)

1. Parse. `--published` on a command other than `release` → **79** (unchanged).
2. With `--published`: `--android`, `--apt`, `--agent-root` → **79** (unchanged).
3. Grammar of `<ref>` → **2** (unchanged).
4. **Host identity** (no docker call): `id -u` = `0` or `id -g` = `0` → **80**:
   `published images do not run as root; this host is <uid>:<gid>. Start as a non-root user`.
   Any other identity passes.
5. Pull (unchanged; 81 / 82 / 1).
6. **Identity declaration**, per pulled image (`docker image inspect` labels):
   - `dev.autonomous.identity` = `any` → accept.
   - Label absent and host `1000:1000` → spec 049 check: `dev.autonomous.uid`/`gid`
     = `1000` else **80** with spec 049's message
     (`published image <ref> is not built for 1000:1000 (labels: …). Build locally: scripts/autonomous build --release`).
   - Label absent and any other host identity → **80**:
     `published image <ref> predates any-identity support and runs only as 1000:1000; this host is <uid>:<gid>. Select a newer reference or build locally: scripts/autonomous build --release`.
7. With `--docker` (unchanged probe), then the normal release sequence.

## Identity passing

No new argument. The wrapper already exports `AUTONOMOUS_UID` / `AUTONOMOUS_GID`
(`id -u` / `id -g`); `compose.yaml` sets `user: "${AUTONOMOUS_UID}:${AUTONOMOUS_GID}"`
on `release`.

## Overlay change

`compose.published-engine.yaml` (only with `--published --docker`, after
`compose.engine.yaml`):

```yaml
services:
  engine:
    image: "${AUTONOMOUS_ENGINE_IMAGE}"
    pull_policy: never
    user: "0:0"
    entrypoint: ["/usr/local/bin/engine-identity.sh"]
    environment:
      AUTONOMOUS_ENGINE_UID: "${AUTONOMOUS_UID}"
      AUTONOMOUS_ENGINE_GID: "${AUTONOMOUS_GID}"
```

`compose.published.yaml` is unchanged. No overlay used without `--published`
changes.

## Exit codes (header updated)

| Code | Meaning |
|---|---|
| 79 | published selection not allowed with this command or option |
| 80 | host identity cannot run this published selection (root host, or a pre-feature reference off 1000:1000, or its labels not 1000:1000) |
| 81 | published image not found |
| 82 | registry denied access |

Existing codes (2, 3, 4, 5, 75, 76, 77, 78) unchanged.

## Hermetic test cases (`container_published_cli_test`)

| Host | Labels (`identity`, `uid gid`) | Expected |
|---|---|---|
| `1003:1003` | `any`, `1000 1000` | starts; argv contains no identity refusal; compose files end with `compose.published.yaml` |
| `1003:100` | `any`, `1000 1000` | starts; `AUTONOMOUS_UID=1003`, `AUTONOMOUS_GID=100` in the compose env |
| `1000:1000` | `any`, `1000 1000` | starts; argv identical to the spec 049 case |
| `1000:1000` | absent, `1000 1000` | starts (spec 049) |
| `1003:1003` | absent, `1000 1000` | 80, pre-feature message, no `up`, no `volume create` |
| `0:0` / `1003:0` | — | 80, root message, no `docker pull` |
| `1003:1003` + `--docker` | release `any`, engine absent | 80 naming the engine reference |
| `1003:1003` + `--docker` | both `any` | compose files include `compose.published-engine.yaml` |
