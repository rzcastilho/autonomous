# 005-removals / 002 — Retire build flags

**Source:** [§ 1.5 What exists, what replaces it, what is deleted](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#15-what-exists-what-replaces-it-what-is-deleted), [§ 3.1 Contents](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#31-contents), [§ 8 Migration and removals](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#8-migration-and-removals)

**Prerequisites:** 002-minimal-base/003-minimal-published-base.md, 005-removals/001-fixed-environment-and-agent-root-removal.md

## Prompt

> There is one way to say what a target needs, the target's `.autonomous.toml`, and the command line no longer offers a second, per-operator way that silently differs between machines. Today `scripts/autonomous build` takes `--web`, `--desktop`, `--android`, `--apt` and `--docker`, and the start commands take `--docker`, all of which change one image shared by every target.
>
> The flags `--web`, `--desktop`, `--android`, `--apt` and `--docker` are removed from every command, together with the Playwright version taken from the operator's shell. Each is refused where it can still be supplied, with a message that names its replacement in the file: `image.capabilities.web`, `.desktop`, `.android`, `.docker`, `image.apt`, and `image.capabilities.web.playwright` for the version. The refusals that existed only because build-only flags could meet a published image go away with the flags. The base stage of the image recipe loses its optional capability and extra-package blocks and the variables it sets unconditionally for capabilities that are off; a capability's variables arrive only with its recipe in the target image. The record of extra packages inside the image and the smoke check that reads it are removed; the committed default package list stays. `scripts/autonomous build` keeps building the local dev, release and engine images, now with no content option. Every start decides the engine sidecar from the file alone.
>
> Operator documentation is rewritten to match: the container guide (system packages, volumes, published images, testing capabilities, Android), the runbook, the enforcement guide, the project instructions file and the example environment file describe the target file as the only place for target needs. Smoke checks that exercised a flag exercise the same capability through a fixture target file.
>
> Acceptance scenarios: when `build --web` is invoked, the command is refused naming `image.capabilities.web`. When `release --docker` is invoked, it is refused naming `image.capabilities.docker`. When the local base is built, it contains no browser, no display stack and no container client, and sets no browser or Android variable. When a target with `docker = true` starts on that base, its target image has the client and the sidecar comes up. When the documentation is searched for the removed flags, they appear only in the retired-surface notes.

## Scope boundary

No capability is removed or changed in content; only the flag surface and the base-stage blocks that served it.
