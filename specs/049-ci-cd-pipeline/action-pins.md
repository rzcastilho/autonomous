# Action pins (T001)

Resolved 2026-11-09 with `gh api repos/<owner>/<repo>/git/ref/tags/<tag>`. All five refs
are lightweight tags (`object.type == commit`), so no dereference was needed.

| Action | Tag | Commit SHA |
|---|---|---|
| `actions/checkout` | v7.0.1 | `3d3c42e5aac5ba805825da76410c181273ba90b1` |
| `actions/cache` | v6.1.0 | `55cc8345863c7cc4c66a329aec7e433d2d1c52a9` |

Usage: `uses: <action>@<sha> # <tag>`.

## Superseded pins

`jdx/mise-action`, `docker/setup-buildx-action` and `docker/login-action` were rejected by the
organisation Actions allowlist (only GitHub-owned and enterprise actions run). They are replaced by:

- `mix-setup`: mise release binary `v2026.9.11` (`linux-x64`), verified with
  `sha256 02a19e4a5eda23cda916503ad09dbc608a249fe7a7d5686c5a74ff3a7ce3b7e0` (GitHub release digest).
  Bump version and digest together.
- `images`/`publish`: `docker buildx create --driver docker-container`, BuildKit `type=local` layer
  cache persisted with `actions/cache` (the `gha` cache needs runtime tokens only the Docker actions export).
- `publish`: `docker login ghcr.io --password-stdin` with `GITHUB_TOKEN`.
