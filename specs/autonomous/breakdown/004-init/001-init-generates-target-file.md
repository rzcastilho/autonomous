# 004-init / 001 — Init generates the target file

**Source:** [§ 5 `init`: the agent generates the file](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#5-init-the-agent-generates-the-file), [§ 6.1 Refusal without the file](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#61-refusal-without-the-file)

**Prerequisites:** 002-minimal-base/001-capabilities-in-target-image.md, 003-target-settings/001-volumes-in-target-file.md, 003-target-settings/002-run-defaults-in-target-file.md, 003-target-settings/003-private-registries.md

## Prompt

> An operator bringing a new repository under the orchestrator runs one command and gets a first `.autonomous.toml` written by an agent that read the repository, already proven to validate and to build. Today the operator works out by trial which packages and toolchains a target needs.
>
> `scripts/autonomous init --target <repo>` starts one agent session on the base image, in a dedicated worktree of the target on a dedicated branch. It is the one command that runs a session for a target that has no file. The agent, not orchestrator code, reads the repository (manager files, CI workflows, compose files, dependency manifests, container recipes, documentation) and decides every value: which toolchain managers exist and how each is installed and run, system packages, capabilities, setup steps, cache volumes, registries, and run defaults it can justify. The orchestrator contains no code that detects or infers a target's needs; the prompt and the file schema are the agent's whole contract. The prompt tells the agent to state only what the repository states (an exact version comes from a repository file, never from a guess), to prefer a manager's own files over setup steps, to leave a key out when the repository gives no evidence, and to end with a rationale per section.
>
> After the session, deterministic checks run in order: the worktree changed only `.autonomous.toml`; the file validates; the target image builds. When a check fails, the violation text or the failing build step and output go back to the agent for exactly one retry. A second failure ends `init` with the failure shown, nothing committed, and the worktree kept for inspection. On success the file is committed on the dedicated branch and the command prints the branch and worktree. `init` refuses before any session when the file already exists in the checkout or on the base branch. It creates no run record and releases no feature; its session is recorded like every other session and is reachable from the console.
>
> Acceptance scenarios: when a repository has `mise.toml` and a CI workflow that installs `libpq-dev`, the generated file declares a manager with `files = ["mise.toml"]` and that package, and the proof image builds. When the first attempt contains an unknown key, the agent receives the violation and the second attempt validates. When the session also edits a source file, `init` reports the stray path and commits nothing. When the checkout already has the file, `init` exits before starting a session.

## Scope boundary

This slice ends with a committed branch; pushing it and opening the pull request is the next slice.

## Open questions

- Unreadable or absent evidence (a repository with no manager file and no CI): whether the agent emits a minimal file or `init` fails.
