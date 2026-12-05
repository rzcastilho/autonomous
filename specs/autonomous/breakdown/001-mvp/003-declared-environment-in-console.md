# 001-mvp / 003 — Declared environment in the console

**Source:** [§ 2.6 Validation](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#26-validation), [§ 6.2 Reading the file](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#62-reading-the-file), [§ 6.6 Operator surface](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#66-operator-surface)

**Prerequisites:** 001-mvp/002-target-image-build.md

## Prompt

> An operator looking at the console sees which environment the running container was built from, so a question such as "is Go in this image, and from which file?" is answered without reading build output.
>
> The wrapper already parses and validates `.autonomous.toml` on the host. This feature delivers the resolved configuration to the container as structured data, the way the applied volume declaration already travels in `AUTONOMOUS_VOLUMES`, so the Elixir application reads it without gaining a TOML dependency. The data carries the target image tag, the declared system packages, each manager (name, declared files, exported path and variables) and the number of setup steps. It is fixed for the life of the container: a change to the file takes effect at the next start, and `continue_run/1` or `resume/2` inside a running container use the container's configuration.
>
> The Configuration page gains a "declared environment" group that shows the target image tag, system packages, managers with their files, and the setup step count. A pure module turns the delivered data into view rows, following the existing pattern of `AppliedVolumes` and `VolumesView`. The start refusals introduced with the file (no target file, build failure) are rendered by `Report.format_reason/1` like every other refusal reason. Markup follows the design constitution: no new color, radius, font-size or spacing literal, and no raw `inspect/1`.
>
> Acceptance scenarios: when a target declares two system packages and one manager with `files = ["mise.toml"]`, the Configuration page lists both packages, the manager name and `mise.toml`, and the image tag printed at start. When the delivered data is absent or malformed (a start outside the wrapper), the page shows the group as unavailable and the console still loads. When the operator edits the file while the container runs, the page keeps showing the configuration the container started with.

## Scope boundary

No setting becomes editable from the console, and run-setting sources are not shown here.
