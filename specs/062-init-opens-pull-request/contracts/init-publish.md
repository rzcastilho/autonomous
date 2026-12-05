# Contract: `init` publish step (container)

## Invocation

Wrapper step 16, only after step 14 (commit) succeeded:

```
docker compose -p autonomous-<segment> <files> run --rm --no-deps -T \
  -e AUTONOMOUS_INIT_STATE=<dir> -e AUTONOMOUS_INIT_ATTEMPT=publish <service> init-session
```

`<files>` are the same overlays as steps 10/12 (SSH agent, gh login). The entrypoint accepts
`AUTONOMOUS_INIT_ATTEMPT` ∈ {`1`, `2`, `publish`}; anything else is still 2. Pre-VM steps are unchanged.

## `Autonomous.Init.Cli.run(%{attempt: :publish})` → `Autonomous.Init.Publish.run/1`

Starts neither `Init.Runtime` nor `jido_claude`: no session can run (FR-015).

1. Read `prepare.json` (repo, remote, base, branch, worktree) and `pr-body.md`. Missing or unreadable ⇒
   print the reason, exit 91 (`publish.json` with `status: "push_failed"`, `pushed: false`).
2. `body = CredentialMask.mask(body, CredentialMask.pairs())`; atomically rewrite `pr-body.md` (0600).
3. `Worktree.push_new(repo, remote, "autonomous-init")`:
   `git [mode args] -C <repo> push <remote> refs/heads/autonomous-init:refs/heads/autonomous-init` with
   `PublishAuth.resolve_push_mode/2` + `network_invocation`. Never `--force`, `--force-with-lease` or `-u`.
   No retry.
   Failure ⇒ `{:publish_failed, :push_failed, %{branch, remote, output}}`.
4. `PullRequest.open(repo, %{head: "autonomous-init", base: base, title: "chore: add .autonomous.toml
   (scripts/autonomous init)", body: body}, gh: runner)`. No retry. `{:error, {:gh_failed, exit, output}}` ⇒
   `{:publish_failed, :pr_failed, %{branch, base, exit, output}}`. `PullRequest.open/3` is new: its
   `:gh` option is a runner `(args, opts) -> {output, exit}` defaulting to `System.cmd("gh", …)`;
   `open/2` calls `open/3` with `[]` and stays byte-identical for feature runs. `Init.Publish` passes the
   `:gh` option / `:init_gh` app env runner (the same seam as Prepare step 3), so tests stub `gh` without
   touching `PATH`.
5. Write `publish.json` (data-model PublishRecord). Print to stderr:
   - published: nothing (the wrapper prints the URL);
   - failed: `PublishOutcome.describe(reason)` with the `autonomous: ` prefix.
6. `System.halt(0)` published, `System.halt(91)` failed.

The publish VM's git calls run with `core.hooksPath=/dev/null` and `core.fsmonitor=false` (`-c` arguments),
so a `pre-push` hook or fsmonitor planted by the session does not run (061 R16).

## Wrapper after the publish container

| Container exit | Wrapper |
|---------------:|---------|
| 0 | `git -C <repo> worktree remove <worktree>` (hardened env). `target_init.py report --outcome published --url <url> [--worktree-kept "<git output>"]`; exit 0 |
| 91 | `target_init.py report --outcome publish_failed`; exit 91 |
| 130/143, or SIGINT/SIGTERM during step 16 | `report --outcome publish_failed --reason interrupted`; exit 91 |
| other | `report --outcome publish_failed --reason publish_container`; exit 91 |

## Output (stdout, after 061's `check 3` line)

Success:

```
autonomous: committed <short sha> on autonomous-init (adds .autonomous.toml)
autonomous: pushed   autonomous-init to <remote>
autonomous: pull request <url>
autonomous: worktree removed <worktree> (branch autonomous-init kept: it is the pull request's head)
autonomous: conversations
autonomous:   <path>
autonomous: proof    <tag>
autonomous: cost     $<sum> (reported|estimate)
autonomous: next     review and merge the pull request, pull it into <repo>, then start with: scripts/autonomous console --target <repo>
```

Worktree removal failed (still exit 0): the `worktree removed` line becomes
`autonomous: worktree kept <worktree>: <git output>; remove it with: git -C <repo> worktree remove --force <worktree>`.

Publish failure (exit 91), after the `PublishOutcome` text the container printed:

```
autonomous: committed <short sha> on autonomous-init (adds .autonomous.toml)
autonomous: publish failed; branch autonomous-init and worktree <worktree> kept, the commit is unchanged
autonomous: conversations
autonomous:   <path>
autonomous: proof    <tag>
autonomous: cost     $<sum> (reported|estimate)
autonomous: next     git -C <repo> push <remote> autonomous-init                      # omitted when publish.json says pushed: true
autonomous: next     cd <repo> && gh pr create --head autonomous-init --base <base> --title 'chore: add .autonomous.toml (scripts/autonomous init)' --body-file <dir>/pr-body.md
```

When step 15a (`target_init.py body`) failed, no publish container ran: there is no `publish.json` and no
`pr-body.md`. The block is the same except that the `body` reason is printed first, the push line is always
printed, and the `gh pr create` line ends `--fill` instead of `--title '…' --body-file <dir>/pr-body.md`,
so both commands run as printed (SC-003). Rule for the push line in every case: printed unless
`publish.json` exists and says `pushed: true`.

`proof` is printed on every outcome after check 3 passed (FR-014).
