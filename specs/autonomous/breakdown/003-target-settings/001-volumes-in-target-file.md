# 003-target-settings / 001 — Volumes in the target file

**Source:** [§ 2.3 Schema](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#23-schema), [§ 2.4 Toolchain managers](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#24-toolchain-managers), [§ 6.5 Volumes](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#65-volumes), [§ 8 Migration and removals](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#8-migration-and-removals)

**Prerequisites:** 001-mvp/002-target-image-build.md

## Prompt

> The volumes that keep a target's caches and build output across restarts are declared in the tracked `.autonomous.toml`, so every operator of that target gets the same volumes without copying a private file between machines. Today the declaration is a host-only `volumes.toml` under the operator's configuration directory, refused if it sits inside the target repository.
>
> The file gains `[[volume]]` entries with the keys the host declaration has today: `name`, `path`, `env` and `path_dirs`, with the same validation rules (name grammar and uniqueness, protected paths, no nested or duplicate paths, reserved variable names, `path_dirs` inside the entry's own `path`). Behaviour after validation is unchanged: labelled named volumes per target segment, ownership prepared before start, variables and `PATH` prefix applied to agent services only, `reset-cache --volume <name>`, `stop --purge`, and the declared-volumes group with space used on the Configuration page. `scripts/autonomous volumes --target <repo>` still shows declared volumes, which are present, and leftovers. Changing `[[volume]]` does not change the target image hash. Two rules are new: one variable is set by at most one entry across managers and volumes, and a manager `path` that is inside a volume's `path`, or contains one, is a violation, because the mounted volume would hide tools installed in the image.
>
> The host declaration is retired. A host `volumes.toml` found for the target's segment refuses the start with a message that says to move its entries into `[[volume]]` and delete the host file. `volumes --init` and its starter text are removed and refused by name. Existing named volumes keep their names and labels, so cached data survives the move.
>
> Acceptance scenarios: when a file declares a volume `go-cache` that the host file declared before, the start reuses the existing volume and its content. When both the tracked entries and a host `volumes.toml` exist, the start is refused naming the host file. When a manager exports `path = ["/opt/toolchain/mise/shims"]` and a volume declares `path = "/opt/toolchain"`, validation reports the overlap. When only a volume entry changes, the target image is reused.

## Scope boundary

Volume behaviour inside the container does not change; only the source of the declaration does.
