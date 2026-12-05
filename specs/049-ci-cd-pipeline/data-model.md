# Data Model: CI/CD Pipeline

**Feature**: 049-ci-cd-pipeline | **Spec**: [spec.md](spec.md) | **Research**: [research.md](research.md)

No Mnesia change (store schema stays v9), no Elixir runtime struct. The entities
below live in workflow runs, the registry, and wrapper state. Each lists where it
lives and the rules that validate it.

## Check run

One `ci.yml` run for one commit.

| Field | Values / source |
|---|---|
| `event` | `pull_request` \| `push:main` \| `push:tag` |
| `commit` | full 40-hex SHA (`github.sha`) |
| `gates` | `compile`, `format`, `test`, `images` — one job each, status `success \| failure \| cancelled` |
| `image_steps` | inside `images`: `build`, then per image (`dev`, `release`): `prepare` (dev only), `start`, `entrypoint`, `browsers`, `display`, `viewer` |
| `publish` | present only for `push:*`; `skipped` unless all gates succeed |

Rules: a newer run for the same pull request cancels the older one; `push:*`
runs are never cancelled. No gate is retried automatically.

## Release

A `publish` job for one commit.

| Field | Rule |
|---|---|
| `kind` | `edge` (push to `main`) \| `version` (tag `vX.Y.Z`) |
| `version` | `kind=version`: `X.Y.Z` from the tag; MUST equal the single `version:` literal in `mix.exs` (FR-016a), else fail before build |
| `commit_tag` | `sha-` + first 12 hex of `commit` |
| `images` | exactly `autonomous-release`, `autonomous-engine` |
| `result rows` | one per (image, tag): `published \| kept \| refused \| failed`, digest, size |

State transitions (per release):

```text
validate (version match) ──fail──▶ failed (nothing pushed)
   │ok
build + load (cache) ──fail──▶ failed
   │
runtime check (release image) ──fail──▶ failed
   │
wave 1: immutable tags, both images
   ├─ version tag exists ─────────────▶ refused (nothing further pushed)
   ├─ commit tag exists, same revision ▶ kept
   ├─ commit tag exists, other revision▶ failed
   ├─ lookup error (not "not found") ─▶ failed
   └─ push error ─────────────────────▶ failed (report lists what was pushed)
   │all published|kept
wave 2: moving tag (edge | latest), both images
   └─ push error ─────────────────────▶ failed (report lists what moved)
   │
succeeded
```

## Published image

A registry entry.

| Field | Value |
|---|---|
| name | `ghcr.io/rzcastilho/autonomous-release` \| `ghcr.io/rzcastilho/autonomous-engine` |
| tags | subset of `{X.Y.Z, sha-<12hex>, edge, latest}` |
| `org.opencontainers.image.version` | `X.Y.Z` or `edge` |
| `org.opencontainers.image.revision` | full commit SHA |
| `org.opencontainers.image.source` | `https://github.com/rzcastilho/autonomous` |
| `org.opencontainers.image.created` | RFC 3339 UTC build time |
| `dev.autonomous.uid` / `dev.autonomous.gid` | `1000` / `1000` |
| `dev.autonomous.variants` | `web,desktop,docker` |

Lifecycle:

- `X.Y.Z` and `sha-…` are immutable once pushed; only `edge` and `latest` move.
- Retention deletes a version iff every tag matches `^sha-[0-9a-f]{12}$` and the
  version is older than 30 days. Any `X.Y.Z`, `edge` or `latest` tag protects it;
  untagged versions are kept and counted.

## Image reference (wrapper input)

`scripts/autonomous release --published <ref>`.

| Field | Rule |
|---|---|
| `ref` | `^[0-9]+\.[0-9]+\.[0-9]+$` \| `edge` \| `latest` \| `^sha-[0-9a-f]{12}$`; else exit 2 |
| `registry` | `$AUTONOMOUS_REGISTRY`, default `ghcr.io/rzcastilho` |
| `release_image` | `<registry>/autonomous-release:<ref>` |
| `engine_image` | `<registry>/autonomous-engine:<ref>` (only with `--docker`) |
| host identity | `id -u` = `1000` and `id -g` = `1000`, else exit 80 |

Refusals, all before any container, network or volume exists:

| Condition | Exit |
|---|---|
| bad `ref` grammar | 2 |
| `--published` on `shell`, `console` or any non-`release` command | 79 |
| `--published` with `--android`, `--apt`, `--agent-root` | 79 |
| host UID/GID ≠ 1000:1000, or pulled image labels ≠ 1000 | 80 |
| registry says not found | 81 |
| registry denies access | 82 |

Host state: `$HOME/.autonomous/published-release` — one line, the full release
image reference of the last successful `--published` start. Read only by
`identity_image` for `stop`, `port`, `viewer`, `remote` when no local image exists.
