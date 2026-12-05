# 005-removals / 001 — Fixed environment and agent root removal

**Source:** [§ 6.3 Missing dependency during a run](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#63-missing-dependency-during-a-run), [§ 8 Migration and removals](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#8-migration-and-removals), [§ 9 Constitution amendment](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#9-constitution-amendment-900), [§ 6.6 Operator surface](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#66-operator-surface)

**Prerequisites:** 001-mvp/002-target-image-build.md, 004-init/002-init-opens-pull-request.md

## Prompt

> A target's environment is exactly what its `.autonomous.toml` declares, for every operator and every run: sessions no longer repair the environment for themselves with root access, and a gap is fixed once, in the file. Today an image built with `--agent-root` gives sessions passwordless `sudo`; what they install lasts until the container stops and is recorded nowhere but a log line.
>
> Agent root is removed entirely: the `--agent-root` build flag and its image content, the entrypoint step and the `AUTONOMOUS_AGENT_ROOT` marker, the `AgentRoot` module with its launch-environment markers, prompt note and install log, and the "agent root" row of the Configuration page. The flag is refused where it can still be supplied, with a message that names `image.apt` and `image.setup` in the target file. Records written earlier that mention agent root still load and render. The constitution passages that describe agent root are removed in the same amendment line as the target file.
>
> In its place, the implement, converge and remediation prompts state that the environment is fixed by `.autonomous.toml`, that a session does not install system packages or toolchains by hand, and that a session that needs one states the missing dependency by name. A feature that cannot proceed for that reason ends in a non-done terminal state whose reason names the dependency; for a backlog feature this parks the run like any other non-done terminal. The operator edits the file in the checkout, restarts the container, which rebuilds the image, and continues the run. When a feature itself changes the environment (a new tool, a version bump in a manager file, a new system package), the session edits `.autonomous.toml` or the manager file in its branch, and the pull request body says the change takes effect after merge and restart.
>
> Acceptance scenarios: when a session needs `libpq-dev` and the image lacks it, the feature ends non-done with a reason naming `libpq-dev`, and the report and Run Detail show it. When the operator adds the package to `image.apt`, restarts and continues, the feature resumes and the package is present. When a feature bumps a tool in `mise.toml`, its pull request body carries the merge-and-restart note. When `build --agent-root` is invoked, the command is refused naming the file keys.

## Scope boundary

The other build flags are retired in the next slice, not here.

## Open questions

- How a session signals a missing dependency: the source prefers reusing an existing gate and reason shape over a new marker.
