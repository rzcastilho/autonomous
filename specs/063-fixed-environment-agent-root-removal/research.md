# Research: Fixed environment and agent root removal

All Technical Context unknowns are resolved below. Each entry: Decision, Rationale, Alternatives.

## R1 — Shape of the missing-dependency reason

**Decision**: `{:needs_human, {:missing_dependencies, [String.t()]}}`, the reason of an
`{:escalated, reason}` transition. The list holds the names parsed from the `## NEEDS HUMAN`
section (R4), in order, deduplicated; it MAY be empty (R4).

**Rationale**: Spec FR-010 asks for the existing `:needs_human` family carrying the names. The
`{:needs_human, sub}` tuple is already the family's shape (029: `:rounds_exhausted`,
`:answer_timeout`, `:drained`, `:restart`). `InteractiveClarify.decide/3` matches only the plain
`{:escalated, :needs_human}` at `:clarify`, so the new tuple never enters the interactive wait.
`Feature`'s terminal reason is a free term in Mnesia: no schema change (stays v11). Every
`Store.Writer` write is already masked (060).

**Alternatives**: plain `:needs_human` plus a side field for the names (a new stored field, schema
bump, two places to read); a new `:missing_dependency` atom family (spec says no new marker or
reason family); `{:failed, …}` (spec forbids `:failed`/`:halted`).

## R2 — Where the scan runs and its precedence

**Decision**: one shared edge function, `NeedsHuman.Scan.missing_dependencies(worktree, feature)`,
returns `nil` (no section, no spec dir, unreadable file) or the parsed name list. It replaces the
private `spec_has_needs_human?/2` in `RunFeaturePhase` (the clarify gate keeps calling it, reading
`!= nil`). Sites and position in each `classify` chain:

| Site | Sessions | Position |
|------|----------|----------|
| `RunFeaturePhase` | `:implement` (whole-list and every scoped chunk), `:converge` | after branch drift and session death; before background wait, incomplete session, artifact gate, converge not-ready |
| `RunRemediation` | pre-phase remediation (013) | after drift and session death; before background wait |
| `RunAutoRemediation` | analyze auto-remediation (017) | same |

On a hit the action returns signal `%{missing_dependencies: names}` with the session's own
outcome (`:ok` or `:error`) and no other gate signal.

**Rationale**: Drift is an integrity failure on the wrong branch, so it must win. A dead session
(034) is retried once; a section left by an earlier escalation must not turn a transient start
failure into a re-escalation before the resumed session had a chance to check. Everything after
that is a symptom of the session stopping on purpose: a session that stopped for a missing
package wrote no implementation (artifact gate), may leave tasks unchecked (chunk progress rows)
or report "not ready" (converge). Naming the cause beats each symptom. Scanning only this
feature's `spec.md` through `SpecDir` keeps the 2026 stacked-worktree fix (a prior feature's
marker never escalates this one).

**Alternatives**: scan only on `:ok` outcomes (a session that errors after writing the section
would fail generically and lose the names); scan in `FeatureRunner` after the call (the chunk loop
and analyze loop decide inside their own modules, so the signal must travel with the session
result like `branch_drift` does); scan every phase (specify/plan/tasks/analyze/describe sessions
neither build nor run the target; out of scope).

## R3 — How the signal becomes a terminal transition

**Decision**:

- `Pipeline.next/3`: one new clause at the top,
  `next(phase, _outcome, %{missing_dependencies: names}) when phase in [:implement, :converge]`
  → `{:escalated, {:needs_human, {:missing_dependencies, names}}}`. Pure; ahead of the error and
  artifact clauses because the action already ordered the signal ahead of them (R2).
- `Chunking.next/2`: new row M right after row D (session death), before row B (background):
  `Map.has_key?(signals, :missing_dependencies)` →
  `{:escalated, {:needs_human, {:missing_dependencies, names}}, state}`. New decision variant
  `{:escalated, reason, state}`. `ChunkRunner` lifts the signal from the session (as it lifts
  `branch_drift`) and, on that decision, sets `terminal_reason: {:escalated, reason}`.
- `FeatureRunner.terminal_override/1`: gains `%{terminal_reason: {:escalated, _} = t} -> t`.
- `AnalyzeRunner`: after each auto-remediation session, a hit patches the agent with
  `terminal_reason: {:escalated, reason}` (new `escalate/4`, same shape as `halt/4`).
- `FeatureRunner` pre-phase remediation: a hit ends the feature `{:escalated, reason}` instead of
  `:remediation_failed`.
- `PhaseStep.retry_reason/1`: a signal map carrying `:missing_dependencies` is never retried
  (short-circuit next to `branch_drift`; otherwise a transient `:error` outcome would retry). A
  gate diversion is never retried past the human (Development Workflow). `SessionRetry.once/2`
  needs no change: it retries only `session_died`, which the classifier orders ahead of the
  scan, so the two signals never co-occur.

**Rationale**: `terminal_reason` is the existing seam both sub-loop modules use to hand a
specific reason to `FeatureRunner` (`{:halted, _}`, `{:failed, _}`); adding `{:escalated, _}`
reuses it instead of a second path. `Pipeline` still sees one transition per phase. Parking,
`stopped_by`, worktree retention and the ad-hoc behaviour are all keyed on the terminal status
`:escalated`, so FR-012 and Story 1 scenario 4 need no new code.

**Alternatives**: map the chunk escalation through `{:failed, _}` (forbidden by FR-010); a new
`Pipeline` gate phase (spec: no new gate).

## R4 — Parsing names from the section

**Decision**: pure `NeedsHuman.dependency_names/1` over the block `NeedsHuman.extract/1`
returns. Every line starting with `- ` or `* ` is one item. The name is the first backtick span
in the item when there is one, else the text before the first ` — `, ` - ` or `:`, trimmed.
Empty names are dropped, names are deduplicated in order, at most 20 names are kept and each is
cut to 100 characters. No bullet item ⇒ `[]`.

**Rationale**: The prompt (R5) teaches one bullet per dependency with the name in backticks, so
the common case is exact. The fallback never invents a name (Principle II: salvage, don't
invent); an empty list still escalates, and the full section stays readable in `spec.md` and on
the Escalations page (which already renders a freeform `## NEEDS HUMAN` block). The bounds keep a
runaway section from bloating the stored reason and every report line.

**Alternatives**: the numbered `### Qn` clarify format (made for questions with options, not
names); treat a section with no bullets as "no hit" (would let a session that stopped and said
so in prose sail into the artifact gate with a generic failure).

## R5 — Prompt note, and how the resumed session clears the section

**Decision**: new `priv/prompts/fixed_environment.md` (contracts/session-prompt.md), appended
to every `:implement` prompt (whole-list and each scoped chunk), every `:converge` prompt, and
every `build_remediation/3` prompt (pre-phase remediation and analyze auto-remediation). It
replaces `agent_root.md` in the same slot (after scope/headless rule, before container-engine
note). The note always carries the resume rule: when `spec.md` already holds a `## NEEDS HUMAN`
section of missing dependencies, check each; delete the whole section only when all are present,
else leave it and end the session.

**Rationale**: FR-013 wants the resumed session told to check and clear, with no new resume
route and the orchestrator never editing `spec.md`. An always-on rule needs no knowledge of
whether this is a resume, which escalation came before, or which phase the checkpoint names. On
a fresh feature there is no section and the rule is inert. Chunk sessions after the first see
the same rule, so a later chunk can also clear it.

**Alternatives**: thread the prior terminal reason into `PhaseRequest` on resume only (new
plumbing through `resume/2`, `continue_run/1` and the checkpoint; misses a resume that starts at
an earlier `:from` phase); let the orchestrator delete the section on continue (forbidden by
FR-013).

**Byte-identity note**: FR-008 requires these prompts to change for every run. FR-016's
byte-identity covers commands and runs in every other respect (request env, tools, permissions,
other phases' prompts). The launch env loses the `AUTONOMOUS_CONTAINER`/`AUTONOMOUS_AGENT_ROOT`
pair, which only agent-root sessions carried; without agent root the env is byte-identical.

## R6 — Manager file list for the environment-change note

**Decision**: no wrapper or JSON change. `target_image.py declared_environment/1` has written
`managers[].files` (repo-relative paths, as declared) into the declared-environment JSON v1 since
054, and `DeclaredEnvironment.Manager.files` already decodes it. The note reads
`DeclaredEnvironment.current/0`; `{:error, _}` ⇒ only `.autonomous.toml` triggers.

**Rationale**: The clarified FR-014 says the JSON "gains" the paths; the code already carries
them. Verified at `scripts/target_image.py` (`"files": list(m.get("files", []))`) and
`lib/autonomous/declared_environment.ex` (`optional_strings(entry, "files", …)`). A test pins it
so a later edit cannot drop it. Principle III limit (1) holds: nothing reads the target file from
a worktree, and nothing under `lib/` reads `.autonomous.toml`.

**Alternatives**: a new JSON field (duplicate of an existing one); read the worktree's
`.autonomous.toml` (forbidden).

## R7 — Environment-change note in the pull request body

**Decision**: pure `Autonomous.EnvironmentChange.pr_note(changed_paths, declared)` returns `""`
or the fixed note (contracts/pr-environment-note.md) naming the matched paths. Inputs come from
the facade's `pr_text/2`: `Worktree.changed_paths(repo, branch, base)` (new; `git diff
--name-only <base>...<branch>`, the change set this pull request proposes, so a stacked feature
counts only its own commits) and `DeclaredEnvironment.current/0`. `PrText.build/3` context gains
`:environment_note` (the rendered string), appended after `Attachments.pr_note/1` and before
`Issue.pr_note/2` so `Closes #N` stays last. A `git diff` failure logs a warning and yields no
note (best-effort, like `store_advanced_with_findings/1`); `verify_publishable/2` has already run
git on the same refs, so this is not expected.

**Rationale**: The decision is a pure function of paths, tested without git. The `describe`
session's own body is kept, the note appended like every other note.

**Alternatives**: ask the `describe` session to mention it (not deterministic; FR-014 is a
MUST); compare against the worktree file contents (forbidden read).

## R8 — Refusing `--agent-root` in the wrapper

**Decision**: in `scripts/autonomous`'s option loop, `--agent-root` (any command, any position)
→ `die 2 "--agent-root is retired: declare system packages in .autonomous.toml (image.apt) or
install steps (image.setup), then restart"`. The `deferred_unknown` path for it (049, exit 79)
is removed; `--apt` keeps its deferral until slice 005-removals/002. `with_agent_root`,
`WITH_AGENT_ROOT` export and the usage lines go.

**Rationale**: The option loop runs before compose resolution, target lookup, pulls, image builds
and any `docker` call, so the refusal creates nothing (FR-002). One code and one message on every
command satisfies SC-003 and the clarified decision (no 79 path).

**Alternatives**: keep "unknown option" usage exit 2 (does not name the replacement, violating
the retired-settings rule); exit 79 under `--published` (rejected in clarify).

## R9 — Image, compose and CI

**Decision**: remove `ARG WITH_AGENT_ROOT` and the agent-root `RUN` block from `Dockerfile`
(sudo, `/etc/sudoers.d/autonomous-agent-root`, `99autonomous-no-remove`), the two
`WITH_AGENT_ROOT` build args in `compose.yaml`, and the name from the `docker-bake.hcl` comment.
Keep `image-runtime-check.sh minimal`'s `absent sudo` group (FR-017 allows absence guards).
`ci_bake_guard_test` keeps refusing `WITH_AGENT_ROOT` in the bake file. `scripts/apt/base-packages`
is untouched. Capability recipes do not install sudo (checked: no match in `scripts/capabilities*`).

**Rationale**: The bake file never passed the arg (published images never had sudo); dev and
local release are the only images that could. Absence checks keep guarding SC-004.

**Alternatives**: leave the ARG with default 0 (a dead knob invites reuse).

## R10 — Container entrypoint

**Decision**: delete `agent_root()` and its three call sites (instance start step 4d,
`init-session`, smoke hook `agent-root`). `AUTONOMOUS_AGENT_ROOT` is neither set nor unset.
`container-smoke.sh sysdeps` keeps its `--apt` and base-package checks and drops the sudo /
agent-root ones; it adds one check that `sudo` is absent from a freshly built dev image.
`container_agent_root_step_test` is deleted; `container_build_options_test` asserts the refusal.

**Rationale**: FR-003. The marker was never operator-supplied (spec Assumptions), so it is not
refused, only gone; a stale `-e AUTONOMOUS_AGENT_ROOT=1` is harmless since nothing reads it.

## R11 — Records that mention agent root (FR-006)

**Decision**: a non-regression test, no migration. Agent root persisted nothing of its own:
`AgentRoot.log_installs/3` only logged, no store field or reason references it. What can mention
it is recorded session text: a pre-063 conversation file or transcript whose prompt carries the
old note. Tests load such a conversation fixture through `ConversationRows`/Transcripts and a
pre-063 run record through `Store` and assert both render.

**Rationale**: Nothing to refuse (Principle II's clean-break rule applies to records written
under a superseded contract that would be misread; recorded text is just text).

## R12 — Constitution amendment

**Decision**: 15.0.0 → **16.0.0** (MAJOR), landed as the first implementation task.

- Principle III gains one bullet: an orchestrator-built image MUST NOT give the session user any
  privilege escalation (no passwordless `sudo`, no setuid helper added for it); a session's
  environment is exactly what the operator's `.autonomous.toml` declares and the image built
  from it; a session MUST NOT be offered a way to install system packages or toolchains, and a
  change to the environment is made in the file (in a feature branch it takes effect after merge
  and restart).
- Principle V: the `## NEEDS HUMAN` rule extends beyond clarify. After every implement, converge
  and remediation session an unresolved section in this feature's `spec.md` MUST escalate the
  feature to `:escalated`, naming what the section names; the orchestrator MUST NOT edit or clear
  it. The interactive-clarify wait stays clarify-only.
- Principle II, retired settings: the example list gains "a build-time privilege option".
- No current passage describes agent root (it lived only in the 6.1.0 and 7.0.0 Sync Impact
  Reports, which stay as history), so FR-007's removal is satisfied by the new prohibition.

**Rationale**: Forbidding a capability operators could opt into, and adding a mandatory
escalation path, are backward-incompatible MUST changes: MAJOR under Governance, same class as
8.0.0–15.0.0.

## R13 — Interactions

- **Clarify-time marker left on resume past clarify**: if an operator resumes at `:plan` or later
  without removing a clarify `## NEEDS HUMAN`, the implement scan escalates. Correct under
  Principle V (an unresolved marker is unresolved); the names are whatever bullets it has.
- **Feature whose own task adds the dependency** (spec edge case): the prompt tells it not to stop
  for a dependency it adds to the file itself; it finishes and gets the PR note (R7).
- **Two or more dependencies**: one bullet each; all names in the reason (R4).
- **Non-package names** (a service): kept verbatim, not classified.
- **Stale local image with sudo**: not inspected; nothing advertises it any more; the next build
  drops it.
- **Ad-hoc feature**: existing non-done handling; nothing new parks.
- **Supersession drain**: the scan is a read after the session; drain behaviour is unchanged.
