# 004-init / 002 — Init opens a pull request

**Source:** [§ 5 `init`: the agent generates the file](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#5-init-the-agent-generates-the-file), [§ 9 Constitution amendment](../../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md#9-constitution-amendment-900)

**Prerequisites:** 004-init/001-init-generates-target-file.md

## Prompt

> The file an agent generated for a target reaches the target's maintainers as a pull request they can review, with the agent's reasoning beside each choice, instead of as an uncommitted file on one operator's machine.
>
> After `scripts/autonomous init --target <repo>` has committed a validated and proof-built `.autonomous.toml` on its dedicated branch, it pushes the branch to the push remote and opens a pull request against the target's base branch. The body explains what the file is, lists per section (managers, system packages, capabilities, setup steps, volumes, registries, run defaults) the evidence in the repository that led to each entry, as the agent stated it, names the target image tag that was built as proof, and says that the file takes effect when it is in the operator's checkout and the container is started again. The command prints the pull request URL and removes the init worktree. This is the single case in which the orchestrator writes a configuration file for a target, and it happens only on an operator's explicit command and only as a pull request; nothing is written into the operator's checkout or into any feature worktree.
>
> `init` checks the publishing credential before it starts the session, with the same assessment the orchestrator uses before a run that will open pull requests: a missing push or pull-request credential refuses `init` naming what is missing, so no session cost is spent on a result that cannot be published. Push and pull-request failures after a successful generation are reported with the existing publish-failure wording, and the branch and worktree are kept so the operator can publish by hand. An existing open pull request from the init branch is reported instead of opening a second one.
>
> Acceptance scenarios: when generation succeeds and credentials are present, a pull request exists whose only changed file is `.autonomous.toml` and whose body has a rationale for each declared manager. When the pull-request credential is missing, `init` exits before any session starts. When the push is rejected, `init` reports a publish failure, keeps the branch, and prints how to push it. When `init` is run again while its pull request is still open, it reports that pull request and starts no session.

## Scope boundary

`init` never updates an existing file and has no regenerate mode.
