# 002-minimal-base / 003 — Minimal published base

**Source:** [§ 3.1 Contents](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#31-contents), [§ 3.2 CI and publishing](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#32-ci-and-publishing)

**Prerequisites:** 002-minimal-base/002-fixture-target-image-in-ci.md

## Prompt

> The image CI publishes contains only what every target uses, so pulling it is fast and its size stops growing with needs that belong to single targets. Today the published image is one fixed flavor with browsers, a desktop stack and a container client for every target.
>
> The published release image becomes the minimal base: the orchestrator release, git, the GitHub CLI, the coding-agent CLI and the runtime it needs, a Python 3 interpreter, the SSH client with the pinned GitHub host keys, the account-identity support that lets it run under any host UID/GID, and the committed default package list (`build-essential`, `make`). It contains no browser, no display stack, no Android SDK, no container client, no `sudo` and no toolchain manager. `docker-bake.hcl` stops setting `WITH_WEB`, `WITH_DESKTOP` and `WITH_DOCKER` for the published targets, and the label `dev.autonomous.variants` is removed or published empty; the wrapper does not read it. The engine sidecar image is still published. The runtime check on the published base keeps `start`, `entrypoint`, `identity`, `worktree` and `stop`; `browsers`, `display` and `viewer` run only against the fixture target image. The publish step summary keeps reporting the size of each published image and no longer lists capability variants.
>
> A target that relied on the old flavor declares `web`, `desktop` or `docker` under `[image.capabilities]` in its `.autonomous.toml`. Documentation of published images says so, and says that every capability, system package and toolchain is now available on a published base through the file.
>
> Acceptance scenarios: when the release image is built by the pipeline, it contains no browser binary and no container client, and its runtime check passes. When a target with `web` declared starts on the new published base, its target image is built with browsers and a session launches them. When a target with no capability declared starts on it, no browser is installed and the start succeeds. When the pipeline publishes, the summary shows the release image size.

## Scope boundary

The local build flags and their blocks in the image recipe are not deleted here; this slice changes only what CI builds and publishes.
