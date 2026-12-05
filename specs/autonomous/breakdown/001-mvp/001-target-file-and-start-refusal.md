# 001-mvp / 001 — Target file and start refusal

**Source:** [§ 2.1 Location and identity](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#21-location-and-identity), [§ 2.2 Shape](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#22-shape), [§ 2.3 Schema](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#23-schema), [§ 2.4 Toolchain managers](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#24-toolchain-managers), [§ 2.6 Validation](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#26-validation), [§ 6.1 Refusal without the file](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#61-refusal-without-the-file), [§ 6.2 Reading the file](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#62-reading-the-file), [§ 9 Constitution amendment](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#9-constitution-amendment-900)

**Prerequisites:** None — first slice of the MVP.

## Prompt

> An operator declares what a target repository needs in one tracked file, `.autonomous.toml` at the target root, and every start checks that file before anything is created. Today nothing about a target's environment travels with the target: needs are spread over build flags, a host-only file and the operator's memory.
>
> This feature introduces version 1 of the file with the `[image]` table only. `version = 1` is required. `image.apt` is a list of system package names with the same name grammar as today's `--apt`. `image.setup` is an ordered list of single-line shell commands. `[[image.manager]]` entries describe toolchain managers free-form: `name` (lowercase letters, digits, hyphens; unique), `install` and `run` (required lists of single-line commands), `files` (repository-relative paths of the target files the manager reads, such as `mise.toml`), `path` (absolute directories) and `env` (string table, with the reserved-variable rules `scripts/volumes.py` already applies). The orchestrator knows no manager by name, and the schema has no key that lists a tool and a version.
>
> `scripts/autonomous` reads the file from the working tree of the `--target` checkout on every `shell`, `console` and `release`, never from a feature worktree. Validation runs on the host with stdlib Python, next to `scripts/volumes.py`, before any image, container, network, volume or store record exists. A missing file refuses the start with a dedicated exit code and a message that names `scripts/autonomous init`; `build`, `stop`, `port`, `viewer`, `remote`, `rpc` and `reset-cache` do not require the file. Constitution Principle III is amended to 9.0.0: the orchestrator reads this one file from the operator checkout only, refuses a target without it, and still writes no configuration into a target except through an operator-invoked `init` that proposes the file as a pull request.
>
> Acceptance scenarios: when the checkout has no `.autonomous.toml`, `release --target <repo>` exits with the dedicated code, names `init`, and creates nothing. When the file has an unknown table, a `token` key and a manager whose `files` entry is `../x`, one start reports all three violations, each naming its key, and exits 2. When the file is valid but differs from its committed version, the start prints one warning naming the file and proceeds. When a session edits the file in a feature worktree, the next start still uses the checkout's copy.

## Scope boundary

This slice validates and refuses; it builds no image, and the `capabilities`, `volume`, `registry` and `run` tables are still refused as unknown.

## Open questions

- Exit code number for "no target file" (not yet assigned in the source).
