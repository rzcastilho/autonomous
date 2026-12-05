# 001-mvp / 002 — Target image build

**Source:** [§ 4.1 Build](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#41-build), [§ 4.2 Identity of an image](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#42-identity-of-an-image), [§ 4.3 Build failure](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#43-build-failure), [§ 4.4 Trust](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#44-trust), [§ 2.4 Toolchain managers](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#24-toolchain-managers)

**Prerequisites:** 001-mvp/001-target-file-and-start-refusal.md

## Prompt

> A target runs in an image built from its own `.autonomous.toml`, so its toolchains and system packages are present before the first session starts instead of being installed by hand at run time. Today one image serves every target and the build receives nothing from the target.
>
> On every `shell`, `console` and `release`, after the file validates, `scripts/autonomous` computes a tag `autonomous-target-<segment>:<hash>` and builds the image when no image with that tag exists. `<segment>` is the existing instance segment. `<hash>` covers the digest of the base image, the normalized `[image]` table and the content of every declared manager file. The base is whatever the start would have used: the published reference given to `release --published`, or the locally built dev or release image. The generated layers follow a fixed order: system packages, then each manager (its `install` commands, a copy of its `files` at their repository-relative paths, its `run` commands, then its `path` and `env`), then `setup` commands. The build context holds the declared manager files and nothing else from the target. Commands run as root inside the build with no host path mounted and no credential present. Installed tools are usable by any non-root user, and manager `path` and `env` reach every session. The agent CLI of the base keeps working when a manager installs another version of the runtime the CLI uses.
>
> The start prints one line with the tag and whether the image was reused or built; on a build it names what changed against the segment's previous image. After a successful build the segment's other target images that no running instance uses are removed, and `stop --purge` removes all of them. A failed build refuses the start with a dedicated exit code, names the failing step and shows the end of the build output, with no container, network, volume or store record created.
>
> Acceptance scenarios: when a file declares a `mise` manager with `files = ["mise.toml"]`, a session finds the tools of `mise.toml` on its `PATH` without installing anything. When only a version in `mise.toml` changes, the next start builds a new tag; when nothing changed, it reuses the image and starts without a build. When a `setup` command exits non-zero, the start names that command and exits with the build-failure code. When the container runs under UID 1003, the manager's tools still execute.

## Scope boundary

Capabilities (browsers, display, Android, container client) are not built here; they stay where the base image has them today.

## Open questions

- Whether commands run as root or as the image user; the source recommends root.
- Whether the image tag is recorded with the run or only printed at start.
