# Data Model: Fixed environment and agent root removal

No Mnesia change: store schema stays **v11**. No new file in a target, a worktree or the state
root. Entities below are terms and texts that already have a home.

## Missing-dependency section (in the feature's `spec.md`)

Written and removed only by sessions; read only by the orchestrator.

| Field | Rule |
|-------|------|
| heading | `## NEEDS HUMAN`, line-anchored (`NeedsHuman.marker/0`) |
| body | up to the next `^## ` heading or EOF (`NeedsHuman.extract/1`) |
| items | one `- ` or `* ` bullet per dependency; name in backticks first, then free text |
| location | this feature's spec dir only (`SpecDir.file(path, feature, "spec.md")`) |

Lifecycle: absent → written by a session that cannot proceed → feature `:escalated` → (operator
edits `.autonomous.toml`, restarts, continues) → resumed session checks each name → section
deleted by the session when all present, else left and the feature re-escalates.

## Dependency names (derived, pure)

`NeedsHuman.dependency_names(block) :: [String.t()]` — contracts/missing-dependency.md §2.
Ordered, deduplicated, ≤ 20 entries, each ≤ 100 characters, possibly `[]`.

## Gate signal

`%{missing_dependencies: [String.t()]}` in an action's `last_signals`. Set by `RunFeaturePhase`
(`:implement`, `:converge`), `RunRemediation`, `RunAutoRemediation` after the drift and
session-death gates. When present, no other gate key is set by the same classification.

## Escalation reason

`{:needs_human, {:missing_dependencies, names}}` inside `{:escalated, reason}`.

- Stored as the feature's existing terminal reason and in the run's `stopped_by`/`stopped_reason`
  when a backlog run parks (existing fields).
- Rendered by `Report.format_reason/1`:
  - `names != []` → `needs human — missing dependencies: <n1>, <n2>, …`
  - `names == []` → `needs human — see ## NEEDS HUMAN in spec.md`
- Run Detail's `format_legacy_reason/1` routes it to `Report.format_reason/1` (no `inspect/1`).

## Chunking decision

New variant `{:escalated, reason, ChunkState.t()}` from `Chunking.next/2` (row M). `ChunkRunner`
maps it to `terminal_reason: {:escalated, reason}`. `FeatureRunner.terminal_override/1` accepts
`{:escalated, _}` alongside `{:halted, _}` and `{:failed, _}`.

## Environment-change note (PR body text)

Pure `EnvironmentChange.pr_note(changed_paths, declared) :: String.t()`.

| Input | Source |
|-------|--------|
| `changed_paths` | `Worktree.changed_paths(repo, branch, base)` — `git diff --name-only <base>...<branch>` |
| `declared` | `DeclaredEnvironment.current/0` (`{:ok, %{managers: [%{files: [...]}]}}` or `{:error, _}`) |

Watched set = `[".autonomous.toml" | all managers' files]` (or just `.autonomous.toml` on
`{:error, _}`). Paths compared after stripping a leading `./`. Output: `""` when no changed path
is watched, else the fixed text of contracts/pr-environment-note.md.

## Prompt note

`priv/prompts/fixed_environment.md` — loaded by `Prompts.load("fixed_environment")`; text fixed
in contracts/session-prompt.md. Replaces `agent_root` in the `Prompts` whitelist.

## Removed entities

| Entity | Where |
|--------|-------|
| `Autonomous.AgentRoot` (`advertised?/1`, `session_env/1`, `prompt_note/1`, `installs/1`, `log_installs/3`) | `lib/autonomous/agent_root.ex` |
| `:agent_root` option of `PhaseRequest.build/3`, `build_remediation/3`, `build_init/1`; `append_agent_root/3` | `lib/autonomous/phase_request.ex` |
| `:agent_root` pass-through | `lib/autonomous/init/session.ex` |
| `Web.AgentRootView`, `:agent_root` assign and "agent root" row | `lib/autonomous/web/agent_root_view.ex`, `config_live.ex` |
| `priv/prompts/agent_root.md` | prompts |
| launch-env markers `AUTONOMOUS_CONTAINER`/`AUTONOMOUS_AGENT_ROOT` on sessions | `PhaseRequest.session_metadata/1` |
| `WITH_AGENT_ROOT` build arg; sudoers drop-in; `99autonomous-no-remove` | `Dockerfile`, `compose.yaml` |
| `agent_root()` step, `agent-root` smoke hook, `AUTONOMOUS_AGENT_ROOT` export | `scripts/container-entrypoint.sh` |
| `--agent-root` acceptance, `with_agent_root`, usage lines | `scripts/autonomous` (now refused, exit 2) |
