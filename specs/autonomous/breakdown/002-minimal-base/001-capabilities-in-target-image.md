# 002-minimal-base / 001 — Capabilities in the target image

**Source:** [§ 2.3 Schema](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#23-schema), [§ 4.1 Build](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#41-build), [§ 4.2 Identity of an image](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#42-identity-of-an-image)

**Prerequisites:** 001-mvp/002-target-image-build.md

## Prompt

> A target that needs browsers, a virtual display, an Android emulator or a container engine says so in `.autonomous.toml`, and only that target pays for it. Today these are build flags that change one image shared by every target, and three of them cannot be used with a published image at all.
>
> The file gains an `[image.capabilities]` table. `web` is `false` or a table `{ playwright = "<exact version>" }`: browsers for end-to-end tests at that version, which must match the version the target's tests use. `desktop`, `android` and `docker` are booleans. Every capability defaults to off. Each capability is a recipe owned by the orchestrator and versioned with it; it installs what the corresponding build flag installs today and sets the variables that belong to it. A recipe takes only the parameters the schema allows, and the file cannot alter a recipe. Capability layers come first in the target image, before system packages, managers and setup steps, and the content of the recipes in use is part of the image hash.
>
> Capabilities also drive the start. `docker = true` adds the container client to the image and makes every `shell`, `console` and `release` bring up the rootless engine sidecar, with the same refusals and cleanup the `--docker` start flag has today. `android = true` adds the device access the emulator needs. `desktop = true` is required for `--viewer`; without it `--viewer` is refused. The Configuration page lists the declared capabilities in the declared-environment group.
>
> Acceptance scenarios: when a file declares `web = { playwright = "1.49.1" }`, a session launches the three browsers of that version. When a file declares `docker = true`, a start without any flag brings up the sidecar and a session can start a container; when it declares `docker = false`, no sidecar exists. When `--viewer` is given for a target without `desktop = true`, the start is refused before anything is created. When an orchestrator upgrade changes a recipe, the next start rebuilds the target image.

## Scope boundary

The existing build flags and the capability content baked into the base image are left in place here; they are retired in later slices.

## Open questions

- Whether an operator can override the Android system image or the browser set; the source recommends no parameter in version 1.
