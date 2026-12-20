<!--
Sync Impact Report
Version change: 18.4.0 → 19.0.0
Bump rationale: MAJOR. Feature 072 (bugfix attempt outcome routing). A MUST is
  weakened: a bugfix feature could not reach `:done` without a confirmed
  `verified` result and any non-verified test result started a reassessment. Now a
  test failure confined to the fix's own tests re-runs `fix` in the same attempt
  (bounded, no revert), and a run that opts in may finish `done` with checks
  deferred to after the merge. Same governance class as 3.0.0 / 4.0.0.
Modified principles:
  - V Human-in-the-Loop Escalation: the bugfix paragraph moves the test-result
    clause out of the review bullet into its own bullet with the bounded re-fix
    exception; the `:done` bullet gains the opt-in verify-after-merge exception
    (recorded, surfaced as a PR checklist, never a status); a closing sentence
    requires every ended attempt's cause to be recorded and shown.
Modified sections:
  - Development Workflow: the gate bullet places the re-fix below the
    verification gate, as the reassessment sits below the review gate.
Added sections: none.
Removed sections: none.
Templates requiring updates: none.
Follow-up TODOs: none.

Prior report (18.4.0):
Version change: 18.3.0 → 18.4.0
Bump rationale: MINOR. Feature 070 (bugfix workflow). Guidance is materially
  expanded: a second workflow kind gets its own gates. Nothing is removed or made
  weaker for the spec-driven workflow.
Modified principles:
  - V Human-in-the-Loop Escalation: the `## NEEDS HUMAN` rule names the bugfix
    attempt's `needs-human.md`; a new paragraph defines the bugfix gates and the
    bounded reassessment below the review gate.
Modified sections:
  - Development Workflow: the first bullet names the bugfix workflow; the gate
    bullet names the review gate and places the reassessment below it.
Added sections: none.
Removed sections: none.
Templates requiring updates: none.
Follow-up TODOs: none.

Prior report (18.3.0):
Version change: 18.2.0 → 18.3.0
Bump rationale: MINOR. Feature 068 (session environment isolation). Guidance is
  materially expanded: sessions stop inheriting the orchestrator's runtime
  variables; a target may still declare them. Nothing else changes.
Modified principles:
  - III Container-bounded: the fixed-environment bullet names the exclusion of
    orchestrator runtime variables from a session's launch environment.
Modified sections: none.
Added sections: none.
Removed sections: none.
Templates requiring updates: none.
Follow-up TODOs: none.

Prior report (18.2.0):
Version change: 18.1.0 → 18.2.0
Bump rationale: MINOR. Feature 067 (fixed-environment misclassification).
  Guidance is materially expanded: one permission is made explicit; nothing is
  removed or made stricter.
Modified principles:
  - III Container-bounded: the fixed-environment bullet defines "the
    environment" as system packages, toolchains and declared capabilities, and
    states that installing the project's own declared dependencies into the
    worktree from its committed manifest and lockfile is not an environment
    change.
Modified sections: none.
Added sections: none.
Removed sections: none.
Templates requiring updates: none.
Follow-up TODOs: none.

Prior report (18.1.0):
Version change: 18.0.0 → 18.1.0
Bump rationale: MINOR. Feature 066 (harness routing per phase). Guidance is
  materially expanded; nothing is removed or made stricter for a target that
  declares no harness route (every request, prompt, image tag, report and PR body
  stays byte-identical to 18.0.0).
Modified principles:
  - V Human-in-the-Loop Escalation: the `[run]` paragraph lists the harness routes
    (`run.harness.default`, `run.harness.<key>`) among the per-run settings an
    operator may declare in `.autonomous.toml`; they are captured with their source.
Modified sections:
  - Development Workflow: the worktree bullet requires the integration directory of
    each routed harness to travel into the worktree (not "the target's own
    `.claude/` content").
  - Technology Stack → Backend: harness descriptions are data under
    `priv/harnesses/`; `claude-agent-acp` remains the only adapter in the image.
Added sections: none.
Removed sections: none.
Templates requiring updates: none.
Follow-up TODOs: none.

Prior report (18.0.0):
Version change: 17.0.1 → 18.0.0
Bump rationale: MAJOR (same class as 8.0.0 through 17.0.0). Feature 065 (harness
  contract v3). Principle III's stated mechanism changes (permission responder
  instead of `bypass_permissions`; the headless-tool exclusion is a prompt rule,
  because the observed harness raises no permission request for those tools).
  Principle IV's measurement order gains a tokens tier. Principle II's
  retired-settings list gains a per-session turn limit.
Modified principles:
  - I: contracts isolated are the jido_harness v3 / ACP surface, not the claude CLI.
  - II: retired-settings examples gain "a per-session turn limit".
  - III: containment mechanism wording (responder; prompt-rule exclusions; env).
  - IV: cost source order and labelling.
Modified sections:
  - Technology Stack → Backend: harness dependency and ACP adapter pin.
Added sections: none.
Removed sections: none.
Templates requiring updates: none.
Follow-up TODOs: re-observe Q1 in the container (T013).

Prior report (17.0.1):
Version change: 17.0.0 → 17.0.1
Bump rationale: PATCH. Documentation refresh after feature 064: the historical
  implementation plan `docs/autonomous-implementation-plan.md` is deleted (its
  scope stopped at feature 019). The Development Workflow bullet that named it
  the source of truth for scope, sequencing and exit criteria now names the
  numbered feature specifications instead. No guarantee changes.
Modified principles: none.
Modified sections:
  - Development Workflow: source-of-truth bullet.
  - Governance: "the implementation plan" now reads "the feature plans".
Added sections: none.
Removed sections: none.
Templates requiring updates: none.
Follow-up TODOs: none.

Prior report (17.0.0):
Version change: 16.0.0 → 17.0.0
Bump rationale: MAJOR (same class as 8.0.0 through 16.0.0). Feature 064 (retire
  build flags). Principle III no longer permits creating the container-engine
  sidecar through an option: `docker = true` in `.autonomous.toml` is the only
  way. Principle II's retired-settings list gains build-time capability and
  package options (`--web`, `--desktop`, `--android`, `--docker`, `--apt`).
  Backward-incompatible MUST changes are MAJOR under Governance.
Modified principles:
  - II Fail Loud at Boundaries: retired-settings examples gain "a build-time
    capability or system-package option".
  - III Container-Bounded Execution: the sidecar is created only through
    `docker = true`; limits (5)-(8) unchanged.
Added sections: none.
Removed sections: none.
Templates requiring updates: none.
Follow-up TODOs: none.

Prior report (16.0.0):
Version change: 15.0.0 → 16.0.0
Bump rationale: MAJOR (same class as 8.0.0 through 15.0.0). Feature 063 (fixed
  environment and agent root removal). Principle III gains a MUST NOT (no
  privilege escalation in an orchestrator-built image; no way for a session to
  install packages or toolchains) and Principle V extends the mandatory
  `## NEEDS HUMAN` escalation past clarify. Backward-incompatible MUST changes
  are MAJOR under Governance.
Modified principles:
  - II Fail Loud at Boundaries: retired-settings examples gain "a build-time
    privilege option".
  - III Container-Bounded Execution: new bullet, a session's environment is
    fixed; a change is made in `.autonomous.toml` and takes effect after merge
    and restart.
  - V Human-in-the-Loop Escalation: an unresolved `## NEEDS HUMAN` section in
    this feature's `spec.md` escalates after implement, converge and
    remediation sessions; the orchestrator never edits or clears it.
    Interactive clarify stays clarify-only.
Added sections: none.
Removed sections: none (agent root lived only in the 6.1.0 and 7.0.0 reports,
  kept as history).
Templates requiring updates: none.
  ⚠ CLAUDE.md, docs/runbook.md, docs/container.md and docs/enforcement.md:
     pending in feature 063 polish task T051.
Follow-up TODOs: none.

Prior report (15.0.0):
Version change: 14.0.0 → 15.0.0
Bump rationale: MAJOR (same class as 8.0.0 through 14.0.0). Feature 062 (init
  opens a pull request). Principle III limits (1) and (3) are relaxed for the
  operator-invoked `init` command: it now publishes its commit. A
  backward-incompatible change to a MUST-level limit is MAJOR under Governance.
Modified principles:
  - III Container-Bounded Execution: limit (1) lets `init` read the proposed
    `.autonomous.toml` from its own dedicated worktree also to describe it in
    the pull request body. Limit (3) says `init` proposes the file as one commit
    on the dedicated branch and publishes it as a pull request: the
    orchestrator's publishing step pushes only that branch, never with force,
    and opens one pull request whose body is fixed text plus the agent's masked
    closing message. The agent's session never holds the publishing credential.
    The publishing-credentials bullet is unchanged.
Added sections: none.
Removed sections: none.
Templates requiring updates: none.
  ⚠ CLAUDE.md, docs/runbook.md, docs/container.md and docs/enforcement.md:
     pending in feature 062 polish tasks (T033, T034).
Follow-up TODOs: none.

Prior report (14.0.0):
Version change: 13.0.0 → 14.0.0
Bump rationale: MAJOR (same class as 8.0.0 through 13.0.0). Feature 061 (init
  generates the target file). Principle III limits (1), (2), (3) and (8) are
  relaxed for the operator-invoked `init` command, and the Persistence
  conversation-file clause gains a session class with no Mnesia record. A
  backward-incompatible change to a MUST-level limit is MAJOR under Governance.
Modified principles:
  - III Container-Bounded Execution: limit (1) lets `init` read the proposed
    `.autonomous.toml` and the manager `files` it names from its own dedicated
    worktree, only to validate and build it. Limit (2) names `init` as the one
    command that runs a session for a target without the file. Limit (3) says
    `init` proposes the file as one commit on a dedicated branch (the pull
    request is a later slice), the one write the orchestrator makes into a
    target. Limit (8) accepts that `init`'s proof build hands declared registry
    tokens to build steps an agent wrote and no human has reviewed, and `init`
    prints one line per variable it hands over.
  - Technology Stack → Persistence: an `init` session's conversation file has no
    Mnesia record; the path `init` prints is its receipt (owner-only, under the
    transcript root).
Added sections: none.
Removed sections: none.
Templates requiring updates: none.
  ⚠ CLAUDE.md, docs/runbook.md, docs/container.md and docs/enforcement.md:
     pending in feature 061 polish tasks (T055-T058).
Follow-up TODOs: none.

Prior report (13.0.0):
Version change: 12.0.1 → 13.0.0
Bump rationale: MAJOR (same class as 8.0.0 through 12.0.0). Feature 060 (private
  registries). Principle III's limit (5), that declared commands run "with no
  credential", is relaxed, and sessions gain one credential class they did not
  have before. A backward-incompatible change to a MUST-level limit is MAJOR
  under Governance.
Modified principles:
  - III Container-Bounded Execution: limit (5) now lets a build step read the
    token of a declared registry, delivered as a build secret for that step only
    and verified absent from every image layer. New limit (8): the file may
    declare `[[registry]]` (a package registry, distinct from the image registry
    of feature 049) and never a credential; tokens come only from the host
    variable `AUTONOMOUS_REGISTRY_TOKEN_<NAME>`, reach agent services and every
    orchestrator session, never the engine sidecar, and are masked wherever
    recorded. The publishing-credentials bullet is unchanged. Apart from the
    agent CLI's own authentication, registry tokens are the only credential class
    a session receives.
Added sections: none.
Removed sections: none.
Templates requiring updates: none.
  ⚠ CLAUDE.md, docs/runbook.md, docs/container.md and docs/enforcement.md:
     pending in feature 060 polish tasks (T034, T035).
Follow-up TODOs: none.

Prior report (12.0.1):
Version change: 12.0.0 → 12.0.1
Bump rationale: PATCH. Feature 059 (run defaults in the target file).
  Clarifies what "explicit" and "per run" mean in Principle V when a value comes
  from the target file's `[run]` table. No guarantee changes: a built-in default
  still never turns interactive clarify on, never raises the threshold and never
  advances past a Critical.
Modified principles:
  - V Human-in-the-Loop Escalation: new paragraph. A per-run setting (interactive
    clarify, threshold, auto-remediation loop and attempt limit, exhaustion
    policy) may be declared in `.autonomous.toml` `[run]`. It counts as an
    explicit per-run choice because it is captured into the run record with
    source `file` and shown on every run surface.
Added sections: none.
Removed sections: none.
Templates requiring updates: none.
  ⚠ CLAUDE.md and docs/runbook.md: pending in feature 059 polish tasks
     (T036, T037).
Follow-up TODOs: none.

Prior report (12.0.0):
Version change: 11.0.0 → 12.0.0
Bump rationale: MAJOR (same class as 8.0.0 through 11.0.0). Feature 058 (volumes
  in the target file). Principle III's limit (6), that the file "MUST NOT name a
  device, a privilege, a mount, or recipe content", is narrowed: the file may now
  declare named volumes (`[[volume]]`), which the orchestrator mounts into agent
  services. A backward-incompatible change to a MUST-level limit is MAJOR under
  Governance.
Modified principles:
  - III Container-Bounded Execution: limit (6) opens with "Apart from (7)"; new
    limit (7): the file may declare Docker named volumes only. Each is labelled
    with the target segment, mounted only into agent services (never the engine
    sidecar), at a validated container path that is not protected, and never as
    a host path or bind mount. An entry may set only non-reserved variables and
    `PATH` directories inside its own path.
Added sections: none.
Removed sections: none.
Templates requiring updates: none.
  ✅ CLAUDE.md, README.md, docs/container.md, docs/runbook.md and
     docs/enforcement.md updated in the same change (feature 058 polish tasks).
Follow-up TODOs: none.

Prior report (11.0.0):
Version change: 10.0.0 → 11.0.0
Bump rationale: MAJOR (same class as 8.0.0, 9.0.0 and 10.0.0). Feature 055
  (capabilities in the target image). Principle III's limit that the sidecar is
  created "only [by] the operator's explicit `--docker` option" is loosened: a
  `docker = true` capability in `.autonomous.toml` now creates it too, and an
  `android = true` capability now selects `/dev/kvm` passthrough for the agent
  container. A backward-incompatible change to a MUST-level limit is MAJOR under
  Governance.
Modified principles:
  - III Container-Bounded Execution: (a) the container-engine sidecar is created
    by the operator's `--docker` option or by `docker = true` in the operator's
    `.autonomous.toml`; (b) new limit (6) on what the file may switch on: only
    orchestrator-owned capability recipes, whose only start-time effects are the
    rootless engine sidecar (`docker`) and `/dev/kvm` passthrough (`android`).
    The file can name no device, privilege, mount or recipe content. The agent
    container still gains no privilege for the sidecar.
Added sections: none.
Removed sections: none.
Templates requiring updates: none.
  ✅ CLAUDE.md, docs/container.md, docs/runbook.md and docs/enforcement.md
     updated in the same change (feature 055 polish tasks).
Follow-up TODOs: none.

Prior report (10.0.0):
Version change: 9.0.0 → 10.0.0
Bump rationale: MAJOR (same class as 8.0.0 and 9.0.0). Feature 053 (target
  image build). Principle III's limit "nothing else under the target configures
  it" is loosened, and target-declared commands become executable. The manager
  `files` that `.autonomous.toml` names are now read and copied into an image
  build, and the commands the file declares run at build, as root. A backward-
  incompatible change to a MUST-level limit is MAJOR under Governance.
Modified principles:
  - III Container-Bounded Execution: (a) manager `files` named by
    `.autonomous.toml` are build inputs, copied verbatim and never interpreted
    by the orchestrator; (b) target-declared commands run only inside an image
    build, as root, with no host path, no credential and no privilege beyond
    the build.
Added sections: none.
Removed sections: none.
Templates requiring updates: none.
  ✅ CLAUDE.md, docs/container.md, docs/runbook.md and docs/enforcement.md
     updated in the same change (feature 053 polish tasks).
Follow-up TODOs: none.

Prior report (9.0.0):
Version change: 8.0.0 → 9.0.0
Bump rationale: MAJOR. Feature 052 (target file and start refusal). Principle
  III's MUST NOT "depend on" a target-repo configuration file is removed: the
  orchestrator now reads exactly one file, `.autonomous.toml`, from the
  operator's `--target` checkout, and a start against a target without it is
  refused (wrapper exit 83). A MUST NOT is removed and a new refusal is added,
  hence MAJOR (same class as 8.0.0). The orchestrator still writes no
  configuration into a target or its worktrees, except through an
  operator-invoked `init` that proposes the file as a pull request.
Modified principles:
  - III Container-Bounded Execution: the "no target-repo pack" bullet is
    replaced by the three limits (one file, operator checkout only, never a
    feature worktree; refusal when absent; no writes except operator-invoked
    `init` as a pull request).
Added sections: none.
Removed sections: none.
Templates requiring updates: none.
  ✅ CLAUDE.md, docs/container.md, docs/runbook.md and docs/enforcement.md
     updated in the same change.
Follow-up TODOs: `init` (proposes the file as a pull request) ships in a later
  slice; the exit-83 message already names it.

Prior report (8.0.0):
Version change: 7.3.1 → 8.0.0
Bump rationale: MAJOR. The target-repo pack is removed as a governed object:
  the orchestrator supplies no pack file into a feature worktree (the marker
  and `.claude/settings.local.json` were inert — every session runs with
  bypassed permissions and receives its shell timeouts through the launch
  environment and inline settings), and preflight no longer inspects a pack
  the target commits (marker contract, legacy scope-guard hook, deny list).
  The MUST "a run MUST NOT start against a pack that does not meet the
  current pack contract" is removed, hence MAJOR. It is replaced by: the
  orchestrator MUST NOT write any configuration file into a target or its
  worktrees, and MUST NOT depend on one.
Modified principles:
  - III Container-Bounded Execution: pack bullet replaced (no pack, nothing
    written, nothing inspected); interactive-session bullet reworded.
  - Development Workflow: worktree bullet (no orchestrator file added).
  - II Fail Loud at Boundaries: code reference only (`TargetPack.verify` is
    now `TargetPreflight.verify`); no rule changes.
Templates requiring updates: none.
  ✅ docs/enforcement.md, docs/runbook.md, docs/container.md, README.md and
     CLAUDE.md updated in the same change.
Follow-up TODOs: none.

Prior report (7.3.1):
Version change: 7.3.0 → 7.3.1
Bump rationale: PATCH. Feature 048 (host SSH agent + read-only gh login,
  research R10). Clarifies where Principle III's boundary sits for publishing
  credentials; no MUST is added or removed.
Modified principles:
  - III Container-Bounded Execution: one bullet added (agent socket and
    read-only gh login mounted into agent services only, never the engine
    sidecar, never key material; session launch envs carry no publishing
    credential).
Templates requiring updates: none.
  ✅ docs and CLAUDE.md updated by feature 048's own tasks (T036–T039).
Follow-up TODOs: none.

Prior report (7.3.0):
Version change: 7.2.0 → 7.3.0
Bump rationale: MINOR. Feature 046 (container engine sidecar, research R10).
  An opt-in container-engine sidecar is the first container in the runtime
  allowed to hold elevated privileges, which changes where Principle III's
  boundary sits. No MUST is removed — the agent container keeps every
  existing restriction — so not MAJOR.
Modified principles:
  - III Container-Bounded Execution: one bullet added (sidecar MAY be
    privileged; the agent container MUST NOT gain any privilege for it; the
    host engine socket MUST NEVER be mounted; the engine sessions control
    MUST run rootless).
Templates requiring updates: none (checked .specify/templates/*; principle-agnostic).
  ✅ docs and CLAUDE.md updated by feature 046's own tasks (T044–T047).
Follow-up TODOs: none.

Prior report (7.2.0):
Version change: 7.1.0 → 7.2.0
Bump rationale: MINOR. Feature 044 (orchestrator-owned target pack, research
  R11). The pack is supplied by the orchestrator into each feature worktree,
  untracked (marker + `.claude/settings.local.json`, shared `info/exclude`);
  a committed pack becomes optional but, when present, MUST still meet
  contract 6. No MUST is removed — the contract-6 guarantee holds for both
  sources — so not MAJOR.
Modified principles:
  - III Container-Bounded Execution: bullets 3–4 reworded (pack source,
    refusal names both remedies, supplying MUST NOT modify a tracked file,
    supplied files exist only in feature worktrees).
Modified sections:
  - Development Workflow: worktree bullet (scaffold travels; pack supplied).
Templates requiring updates: none (principle-agnostic).
  ✅ docs and CLAUDE.md updated by feature 044's own tasks (T035–T038).
Follow-up TODOs: none.

Prior report (7.1.0):
Version change: 7.0.0 → 7.1.0
Bump rationale: MINOR. Feature 040 (live and durable agent conversation view,
  research R13). Technology Stack → Persistence materially expanded: the
  full-conversation file under the repository's transcript root is the one
  permitted durable artifact outside Mnesia. Mnesia stays authoritative for
  whether a conversation was captured and where; the file is owner-only
  (directories 0700, file 0600), never inside a target working tree, never
  loaded by a listing, and a recorded-but-missing file is reported as missing
  (Principle II). No MUST is removed, so not MAJOR.
Modified principles: none.
Modified sections:
  - Technology Stack → Persistence (run state): new "conversation file" bullet.
Templates requiring updates: none (checked .specify/templates/*; principle-agnostic).
  ✅ docs/runbook.md, docs/container.md, docs/workflow.md and CLAUDE.md updated
     by feature 040's own implementation (T058), in the same change.
Follow-up TODOs: none.

Prior report (7.0.0):
Version change: 6.1.0 → 7.0.0
Bump rationale: MAJOR. Feature 039 (remove cost budget breaker and strict
  containment profile, research R12). Two MUST-level guarantees are removed,
  the same class of backward-incompatible change as 6.0.0:
  - Principle IV no longer bounds spend. The `Ledger` cost circuit breaker
    (reserve, budget, trip) is gone; cost MUST still be measured per phase
    attempt (actual preferred, estimate fallback), rolled up and shown, and
    MUST NOT gate any work. Drain-don't-kill is kept for supersession and
    persistence draining.
  - Principle III no longer has profiles. The former `permissive` set is the
    one behaviour for orchestrator sessions; the `strict` default, the
    scope-guard hook, its sudo grammar, the resume profile lock and the
    "containment was relaxed" visibility obligation are gone. The container is
    the supported runtime and outer boundary; a non-container start warns
    loudly and proceeds; the committed pack MUST meet the current contract or
    preflight fails loud.
  Principle numbering is kept (other specs cite III/IV/V by number).
Modified principles:
  - III. Least-Privilege Containment (Fail-Closed) → Container-Bounded Execution
  - IV. Cost-Bounded Autonomy (Drain, Don't Kill) → Cost Transparency; Drain, Don't Kill
  - V. Human-in-the-Loop Escalation: "a tripped cost breaker" dropped from the
    interactive-clarify exit list; "subject to the cost breaker" dropped from
    the remediation loop
  - VII. Operator Surfaces Tell the Truth: global run state is run state,
    subject and run spend; the budget gauge and breaker status rules are gone
  - I. Pure Core: `Ledger` described as the cost accumulator
Modified sections:
  - Technology Stack → Backend: `Ledger` is the cost-accumulator `GenServer`
  - Quality & Test Discipline: breaker test bullet → release and drain logic;
    hook red-team bullet deleted with the hook
Templates requiring updates: none (checked .specify/templates/*; principle-agnostic).
  ✅ docs/design-constitution.md §185 amended in the same change (topbar shows
     run spend, no gauge/limit/breaker).
  ⚠️ docs/enforcement.md, docs/runbook.md, docs/container.md, docs/workflow.md,
     README.md and CLAUDE.md describe current code; updated by feature 039's own
     implementation (US3), in the same change that makes them false.
Follow-up TODOs: none.

Prior report (6.1.0):
Version change: 6.0.2 → 6.1.0
Bump rationale: MINOR. Feature 037 (container system packages, research R11).
  Principle III's `strict` profile gains one bounded exception: the scope-guard
  hook MAY allow a privileged package-manager command when both the
  in-container marker and the verified agent-root marker are present, and only
  when every privileged part refreshes the package index, installs packages, or
  queries the package database. Removal, upgrade, local package files, options
  that execute commands, and every other privileged command stay denied. Without
  both markers `strict` is unchanged, so this narrows an existing MUST under an
  explicit, verified condition rather than redefining it. The exception relies
  on the container as the outer boundary.
Modified principles:
  - III. Least-Privilege Containment (Fail-Closed): one `strict` bullet added.
Templates requiring updates: none (checked .specify/templates/*; no stale references).
Follow-up TODOs: none.

Prior report (6.0.2):
Version change: 6.0.1 → 6.0.2
Bump rationale: PATCH. Feature 033 (operator console UX polish, research R8).
  Four `docs/design-constitution.md` §II token values move to meet the WCAG AA
  4.5:1 text/chip-fill floor: `--text-faint` #5a6274→#7a8296, `--pending`
  #64748b→#94a3b8, `--blocked` #475569→#828ea3, and `--failed` #f43f5e→#f6506a (4.32:1 in a chip fill
  over `--raised`, caught by the new G-contrast guard). No principle added, removed or
  relaxed; no MUST changes. Pending/blocked stay desaturated slate.
Modified principles: none (Principle VII token values only, by reference).
Templates requiring updates: none.
Follow-up TODOs: none.

Prior report (6.0.1):
Sync Impact Report
Version change: 6.0.0 → 6.0.1
Bump rationale: PATCH. Clarification only (feature 032, research R10): the
  Principle III permissive bullet now names the background-watcher tool
  (`Monitor`) among the headless tool exclusions. It is a background-wait tool,
  the stated purpose of that exclusion. No MUST is added, removed or relaxed.
Modified principles: none (wording clarification in III).
Templates requiring updates: none.
Follow-up TODOs: none.

Prior report (6.0.0):
Version change: 5.0.0 → 6.0.0
Bump rationale: MAJOR. Principle III was unconditional: the scope-guard hook
  "MUST deny out-of-tree writes and dangerous Bash" and per-phase permissions
  "MUST further narrow tools per phase", for every session in a target repo.
  Both are now conditional on a per-run containment profile. That redefines a
  principle guarantee, the same class of change as the 3.0.0, 4.0.0 and 5.0.0
  amendments. `strict` is the default and keeps every earlier MUST verbatim,
  and push and network denial are now named explicitly (they were enforced by
  the pack's settings.json before). `permissive` is an explicit, recorded,
  resume-locked opt-in with no pack deny list and no floor (feature 030,
  Clarifications 2026-09-28). Fail-closed parsing and strict-on-undecided
  origin hold under every profile. Human-started interactive sessions are no
  longer subject to pack denials.
Modified principles:
  - III. Least-Privilege Containment (Fail-Closed): the title is unchanged.
    The principle gains the strict/permissive profiles, session-origin rules,
    the resume lock, the visibility obligation, and a 6.0.0 rationale
    paragraph. The claim "the adapter runs the CLI with
    `--dangerously-skip-permissions`" is dropped: the SDK path passes
    `--permission-mode` (specs/030-permissive-containment/research.md R2).
Modified sections:
  - Quality & Test Discipline: hook red-team covers every profile and
    origin, under a pinned environment.
Added principles: none
Added sections: none
Removed sections: none
Templates requiring updates:
  ✅ .specify/templates/plan-template.md: the Constitution Check is
     principle-agnostic
  ✅ .specify/templates/spec-template.md: no principle-specific references
  ✅ .specify/templates/tasks-template.md: no principle-specific references
  ✅ .specify/templates/checklist-template.md: generic, no change
  ⚠️ docs/enforcement.md, docs/runbook.md, docs/harness-contract.md and
     CLAUDE.md describe current code, including the stale
     `--dangerously-skip-permissions` claim. They are updated in the same
     change as the feature 030 implementation (spec FR-017), not ahead of the
     code.
  ⚠️ priv/target_pack/.claude/ (settings.json deny list, scope_guard.py) still
     implements the 5.0.0 rule set until feature 030 lands. Under `strict` that
     is decision-compatible with 6.0.0 for orchestrator sessions. Only the
     human-session and permissive clauses wait on the code.
Follow-up TODOs: none. Operator decisions recorded in
  specs/030-permissive-containment/spec.md Clarifications: no host-destroying
  floor, full tool set for every phase, `strict` as the shipped default.

Prior report (5.0.0):
Version change: 4.0.0 → 5.0.0
Bump rationale: MAJOR. Principle V's clarify escalation was unconditional:
  "MUST escalate … on an unresolved `## NEEDS HUMAN`". Under a per-run opt-in
  mode it is now conditional. This is a redefinition of a principle guarantee,
  the same class of change as the 3.0.0 and 4.0.0 amendments. With the mode off
  (the default), behaviour is byte-identical to 4.0.0. With it on, the feature
  waits in a non-terminal `:awaiting_answers` state and a human operator answers
  the open questions. Clarify then re-runs with the answers as authoritative
  input. Every exit other than an answer falls back to the old escalation
  exactly: timeout, exhausted rounds, breaker, supersession drain, or restart.
  No ambiguity is resolved without a human.
Modified principles:
  - V. Human-in-the-Loop Escalation (the clarify escalation gains a bounded,
    opt-in, human-answered wait ahead of it; rationale paragraph for 5.0.0)
Modified sections:
  - Development Workflow (a clarify re-run carrying human answers is not a
    "retry past the human")
Added principles: none
Added sections: none
Removed sections: none
Templates requiring updates:
  ✅ .specify/templates/plan-template.md — Constitution Check is principle-agnostic
  ✅ .specify/templates/spec-template.md — no principle-specific references
  ✅ .specify/templates/tasks-template.md — no principle-specific references
  ✅ .specify/templates/checklist-template.md — generic; no change
  ⚠️ docs/design-constitution.md — a new `:awaiting_answers` status needs its
     own status color and token (Principle VII: one color per status). The
     change lands with feature 029 under the Governance procedure.
  ⚠️ CLAUDE.md ("the clarify gate is the one that has no knobs at all") and
     docs/runbook.md (NEEDS HUMAN operator flow) describe current code. They
     are updated in the same change as the feature 029 implementation (spec
     FR-020), not ahead of the code.
Follow-up TODOs: none deferred. The amendment ratifies specs/029-interactive-clarify
  (FR-019) ahead of its plan.

Prior report (4.0.0):
Version change: 3.0.0 → 4.0.0
Bump rationale: MAJOR — Principle V's last absolute bound is relaxed. Through
  3.0.0 a constitution Critical finding halted "unconditionally, at every
  policy and every threshold", and the text said in as many words that no
  configuration may relax it. This amendment brings Critical under the exact
  rule 3.0.0 wrote for High: the run's exhaustion policy decides, and only in
  the one cell where the auto-remediation loop already spent its attempt limit
  on that very finding. *escalate* (the default) keeps today's halt
  byte-for-byte at every threshold, so any run that did not explicitly opt in
  is unchanged; *proceed* advances past the residual Critical with the same
  durable `advanced_with_findings` record, report line, console block, and PR
  note the High branch already carries — plus a PR note that names the advance
  as a constitution violation and the reviewer as the only remaining gate.
  Thresholds still cannot let a Critical through: Critical is the top of the
  severity ordering, so there is no floor to raise above it.
Modified principles:
  - V. Human-in-the-Loop Escalation (the Critical halt is exhaustion-policy
    governed rather than absolute; the compensating record/surface obligation
    3.0.0 introduced now covers Critical, and names it as such to the reviewer)
Added principles: none
Added sections: none
Removed sections: none
Templates requiring updates:
  ✅ .specify/templates/plan-template.md — Constitution Check is principle-agnostic
  ✅ .specify/templates/spec-template.md — no principle-specific references
  ✅ .specify/templates/tasks-template.md — no principle-specific references
  ✅ .specify/templates/checklist-template.md — generic; no change
  ⚠️ specs/017-analyze-auto-remediation/, specs/021-analyze-exhaustion-policy/ —
     historical spec artifacts, deliberately left as written: they record what
     those features shipped under 2.0.0/3.0.0, and their "Critical is
     unaffected" statements are now superseded by this amendment rather than
     wrong at the time. `docs/` and `CLAUDE.md` carry the current behaviour.
Follow-up TODOs: none — the amendment lands in the same change as the code and
  tests that implement it. Operator decision recorded: the previous absolute
  Critical bound was judged too rigid in live operation, since the loop can
  already remediate Criticals and only the post-exhaustion gate was fixed.

Prior report (3.0.0):
  Version change: 2.2.0 → 3.0.0
  Bump rationale: MAJOR — Principle V's exhaustion guarantee is redefined in a
    backward-incompatible way. Today "on exhaustion the gate decides the outcome
    from the final analyze run under the rules above, unchanged" holds
    unconditionally. This amendment adds a per-run **exhaustion policy**
    (*escalate*, default — today's behaviour, byte-identical; *proceed* — advance
    past a residual High finding instead of escalating) that a run can select, so
    a human-facing terminal state that was previously unconditional on exhaustion
    becomes configurable away for exactly one cell: residual High, exhaustion
    reached, threshold High or lower. That is the same shape of relaxation the
    2.0.0 amendment made MAJOR (threshold-governed High), not an MINOR expansion —
    precedent followed exactly. Critical is untouched: it halts unconditionally at
    every policy and every threshold, matching how 2.0.0 also left Critical
    absolute. The relaxation is paired with a new, compensating obligation this
    amendment also adds: under *proceed*, the findings advanced past MUST be
    recorded durably and surfaced to the pull request reviewer — the last
    remaining human gate — so an unattended advance is never silent.
  Modified principles:
    - V. Human-in-the-Loop Escalation (exhaustion is now policy-governed for High;
      Critical still unconditionally halts; advancing past findings under
      *proceed* MUST be recorded and surfaced to the PR reviewer)
  Added principles: none
  Added sections: none
  Removed sections: none
  Templates requiring updates:
    ✅ .specify/templates/plan-template.md — Constitution Check is principle-agnostic
    ✅ .specify/templates/spec-template.md — no principle-specific references
    ✅ .specify/templates/tasks-template.md — no principle-specific references
    ✅ .specify/templates/checklist-template.md — generic; no change
    ✅ specs/021-analyze-exhaustion-policy/plan.md — Complexity Tracking already
       cites this amendment by version and records the rejected simpler
       alternatives
  Follow-up TODOs: none — the amendment lands in the same change as the code and
    tests that implement it (FR-016).

Prior report (2.2.0):
  Version change: 2.1.0 → 2.2.0
  Bump rationale: MINOR — one new principle (VII) and one new normative section
    (Operator Surface Design) are added, adopting docs/design-constitution.md as a
    binding visual + interaction contract for operator-facing surfaces. No existing
    principle is removed, redefined, or weakened: I–VI stand unchanged in text and
    in force, and the only edit to an existing section is a cross-reference added
    to Technology Stack → Frontend. This mirrors the reasoning that made 1.1.0
    MINOR (new principle VI + new Technology Stack section). It is not MAJOR
    because no governance bound is relaxed — the amendment only adds constraints,
    and the surfaces it constrains previously had no constitution-level design
    rules at all.
  Modified principles: none (I–VI unchanged)
  Added principles:
    - VII. Operator Surfaces Tell the Truth
  Added sections:
    - Operator Surface Design
  Modified sections:
    - Technology Stack → Frontend (cross-reference to Operator Surface Design; the
      no-Node/npm and no-CSS-framework bar is unchanged)
  Removed sections: none
  Templates requiring updates:
    ✅ .specify/templates/plan-template.md — Constitution Check is principle-agnostic
    ✅ .specify/templates/spec-template.md — no principle-specific references
    ✅ .specify/templates/tasks-template.md — no principle-specific references
    ✅ .specify/templates/checklist-template.md — generic; no change
    ⚠ docs/design-constitution.md — normative by reference but UNCOMMITTED as of
       this amendment. It MUST be committed in the same change; a constitution that
       cites an untracked file cites nothing (Principle II).
    ⚠ specs/011-control-plane-ui-redesign/contracts/design-system.md — the
       feature-local predecessor. Left as-is: it is an accurate record of what 011
       shipped. It is nonetheless superseded — docs/design-constitution.md is the
       authority for any new or redesigned surface.
    ⚠ priv/static/assets/console.css — shipped tokens predate the contract and
       diverge from it in name and in value: `--border`/`--border-strong` hold the
       contract's `--border-subtle`/`--border` values; `--muted` is the contract's
       `--text-faint`, with `--text-secondary`/`--text-muted` absent;
       `--accent-2: #4b2fd6` vs the contract's `--accent-deep: #5a3fe0`;
       `--card`/`--raised` and the status-token block are missing; status pills use
       a `20` alpha suffix where the contract specifies `1a` fill + `40` border.
       Reconciliation is a recorded feature, not silent drift — see Operator
       Surface Design.
    ⚠ CLAUDE.md — its Frontend/observability description does not mention a design
       contract. Update when the reconciliation feature lands.
  Follow-up TODOs:
    - Commit docs/design-constitution.md (blocking; see above).
    - Open a feature to reconcile console.css and the shared components with the
      contract's token set, recording any deliberate divergence in that feature's
      Complexity Tracking.

Prior report (2.1.0):
  Version change: 2.0.0 → 2.1.0
  Bump rationale: MINOR — three clauses are materially rewritten because feature
    019-stacked-sequential-only retires their *subjects*, not because any
    governance bound is relaxed. Principle II loses the dangling-prereq/cycle
    guard (prerequisites cease to exist) and gains three explicitly named
    refusals, one of which — raise on numerically-equal feature numbers — is the
    direct replacement guard; the other two (retired settings, records predating
    a recorded clean break) are new loud failures the principle did not
    previously mandate. The Persistence subsection admits a "refusal migration"
    as a legitimate, versioned migration outcome for a recorded clean break,
    while keeping the existing ban on silently dropping state and adding an
    explicit ban on auto-deleting it at startup. The Development Workflow
    worktree clause drops the cross-feature parallelism it assumed; worktrees,
    branch naming, scaffold travel, and the `specify init` prohibition are
    unchanged. Net effect is more mandated loud failures and fewer permitted
    silent ones — an expansion of governance, so MINOR rather than MAJOR
    (contrast 2.0.0, which weakened an unconditional escalation guarantee and
    was MAJOR for exactly that reason).
  Modified principles:
    - II. Fail Loud at Boundaries (backlog guard replaced; three named refusals
      added: ambiguous ordering, retired settings, pre-clean-break records)
  Added principles: none
  Removed principles: none
  Modified sections:
    - Technology Stack → Persistence (schema-evolution bullet: refusal
      migrations permitted for a recorded clean break; auto-delete at startup
      banned)
    - Development Workflow (worktree bullet: one feature at a time)
  Added sections: none
  Removed sections: none
  Templates requiring updates:
    ✅ .specify/templates/plan-template.md — Constitution Check is principle-agnostic
    ✅ .specify/templates/spec-template.md — no principle-specific references
    ✅ .specify/templates/tasks-template.md — no principle-specific references
    ✅ .specify/templates/checklist-template.md — generic; no change
    ✅ specs/019-stacked-sequential-only/plan.md — Constitution Check conditionals
       and Complexity Tracking already cite this amendment by version
    ⚠ CLAUDE.md — describes `Feature.prereqs`, `Backlog`'s DAG validation,
       `Release.next_wave/4`, and git-worktree parallelism across features. Left
       as-is deliberately: those descriptions are accurate for the code on `main`
       today. They are updated by 019's own implementation, in the same change
       that makes them false (tracked in specs/019-stacked-sequential-only/plan.md
       § Project Structure).
    ⚠ docs/breakdown-format.md, docs/workflow.md, docs/runbook.md — same reason,
       same tracking.
  Follow-up TODOs: none

Prior report (2.0.0):
  Version change: 1.3.0 → 2.0.0
  Bump rationale: MAJOR — Principle V's analyze-gate rule is redefined in a
    backward-incompatible way. The unconditional guarantee "the analyze gate MUST
    escalate to `:escalated` on a High finding" no longer holds: the gate is now
    governed by the run's severity threshold, so a run configured with threshold
    Critical advances past a High finding instead of diverting it to a human.
    Under the default threshold (High) behaviour is byte-identical to 1.3.0, but
    the *guarantee* is weakened — an operator can now configure away a
    human-facing terminal state that was previously unconditional. That is a
    relaxation of a governance bound, not an expansion of one, so it is MAJOR
    rather than MINOR (contrast 1.2.0, which only *added* a bounded pre-gate loop
    underneath an unchanged gate).
  Modified principles:
    - V. Human-in-the-Loop Escalation (analyze gate is now threshold-governed;
      Critical still unconditionally halts)
  Added principles: none
  Added sections: none
  Removed sections: none
  Templates requiring updates:
    ✅ .specify/templates/plan-template.md — Constitution Check is principle-agnostic
    ✅ .specify/templates/spec-template.md — no principle-specific references
    ✅ .specify/templates/tasks-template.md — no principle-specific references
    ✅ .specify/templates/checklist-template.md — generic; no change
    ✅ specs/017-analyze-auto-remediation/spec.md — US3 acceptance scenario 2 and
       FR-006 updated to the threshold-governed gate
  Follow-up TODOs: none

Prior report (1.3.0):
  Version change: 1.2.0 → 1.3.0
  Bump rationale: MINOR — the Technology Stack section is materially expanded with a
    new normative "Persistence (run state)" subsection adopting Mnesia, and its
    previous "there is no database" clause is replaced. No principle was removed,
    redefined, or made backward-incompatible; Principles I–VI are unchanged in text
    and in force. Treated as MINOR rather than MAJOR by the same reasoning that made
    1.1.0 (which introduced the Technology Stack section) a MINOR bump: the section is
    normative stack guidance, not a governance principle.
  Modified principles: none (I–VI unchanged)
  Added principles: none
  Added sections:
    - Technology Stack → Persistence (run state)
  Modified sections:
    - Technology Stack → Backend: "there is no database — run/checkpoint state is
      file-backed" replaced with a pointer to the Persistence subsection
    - Technology Stack → Frontend: console authority clause now names persisted run
      state rather than file-backed run state
  Removed sections: none
  Templates requiring updates:
    ✅ .specify/templates/plan-template.md — Constitution Check is principle-agnostic
       ("[Gates determined based on constitution file]"); no change needed
    ✅ .specify/templates/spec-template.md — no stack-specific references; no change
    ✅ .specify/templates/tasks-template.md — no stack-specific references; no change
    ✅ .specify/templates/checklist-template.md — generic; no change
    ✅ CLAUDE.md — contains no no-database claim; no change
    ⚠ Historical artifacts NOT rewritten (deliberate): specs/008, 014, 015, 016, 017
       plan.md/data-model.md state "no database — durable state is file-backed". Those
       are accurate records of what those features shipped against and are left as-is;
       specs/018-unified-run-persistence supersedes them going forward.
  Follow-up TODOs: none

Prior report (1.2.0):
  Version change: 1.1.0 → 1.2.0
  Bump rationale: MINOR — Principle V materially expanded to permit a bounded,
    pre-gate auto-remediation loop with a halt-on-exhaustion guarantee; no
    principle removed or made backward-incompatible.
  Modified principles:
    - V. Human-in-the-Loop Escalation (bounded pre-gate loop + guarantees)
  Added principles: none
  Added sections: none
  Removed sections: none
  Templates requiring updates:
    ✅ .specify/templates/plan-template.md — Constitution Check is
       principle-agnostic; no change needed
    ✅ .specify/templates/spec-template.md — no principle-specific references
    ✅ .specify/templates/tasks-template.md — no principle-specific references
    ✅ .specify/templates/checklist-template.md — generic; no change
  Follow-up TODOs: none

Prior report (1.1.0):
  Version change: 1.0.0 → 1.1.0
  Bump rationale: MINOR — added one new principle (VI) and one new normative
    section (Technology Stack); no existing principle removed or redefined.
  Modified principles: none (I–V unchanged)
  Added principles:
    - VI. Idiomatic Elixir/OTP & Functional Design
  Added sections:
    - Technology Stack
  Removed sections: none
  Templates requiring updates:
    ✅ .specify/templates/plan-template.md — Constitution Check is principle-agnostic
       ("[Gates determined based on constitution file]"); no change needed
    ✅ .specify/templates/spec-template.md — no principle-specific references; no change
    ✅ .specify/templates/tasks-template.md — no principle-specific references; no change
    ✅ .specify/templates/checklist-template.md — generic; no change
  Follow-up TODOs: none

Prior report (1.0.0):
  Version change: (unversioned template) → 1.0.0
  Initial ratification — all placeholder tokens replaced with concrete,
  project-specific principles for autonomous. Added principles I–V;
  added sections Quality & Test Discipline and Development Workflow.
-->

# autonomous Constitution

## Core Principles

### I. Pure Core, Isolated Contracts

The pure logic layer (`Feature`, `Config`, `Pipeline`, `Release`, `Backlog`,
and the `Ledger` cost accumulator) MUST NOT depend on the CLI, the harness, or Jido. All fast-moving
external contracts (the harness library `jido_harness` v3 and the Agent Client
Protocol, each provider's ACP adapter surface, model catalog aliases) MUST be isolated behind an explicit boundary so pure logic never
encodes a guess about them. Decision surfaces MUST be side-effect free: gate
signals are extracted upstream and passed in as arguments, not read inside the
transition logic.

Rationale: The pipeline drives external tools whose contracts change without
notice. Keeping decisions pure makes the whole control plane unit-testable
without a CLI or a worktree, and confines every contract drift to one adapter.

### II. Fail Loud at Boundaries

Invalid input MUST be rejected at the edge, never carried silently inward.
Preflight verification (`TargetPreflight.verify`) MUST fail while a target repo is
unready (template constitution marker present, or uncommitted scaffold).
Parsers MAY salvage recoverable partial output, but MUST NOT invent data to
paper over a malformed contract.

Three refusals are named explicitly because each guards an input that would
otherwise be carried inward silently:

- **Ambiguous ordering.** The backlog loader MUST raise at load time when two
  features claim numerically equal numbers, naming every conflicting file.
  Execution order has exactly one input — the operator's numbering — so an
  ambiguity in it MUST NOT be resolved by picking a file arbitrarily.
- **Retired settings.** A setting the system no longer honours (a run-mode
  flag, a concurrency limit, a spend budget, a containment profile, a build-time privilege option,
  a build-time capability or system-package option, a per-session turn limit) MUST be refused on every surface that can supply
  it — start options, environment variables, and stored configuration alike —
  rather than accepted and ignored. Accepting a value the system will not act
  on is indistinguishable, to an operator, from acting on it.
- **Records predating a recorded clean break.** A persisted record written
  under a superseded contract MUST be refused by name rather than interpreted
  under the current one.

Rationale: An autonomous pipeline runs unattended for long stretches. A silent
bad state compounds across phases and features; a loud early failure is cheap to
diagnose and stops waste before spend. The three named refusals are the cases
where the wrong input is *plausible* — a renumbered backlog, a habitual export,
an upgraded install — and therefore the cases where silence is most costly.

### III. Container-Bounded Execution

Headless sessions run without a human to approve tool calls. There is exactly
**one** containment behaviour for orchestrator-started sessions:

- every phase gets the same full tool set (file writes, Bash, network). Every
  permission request a session raises is granted by the orchestrator (the
  session's permission responder), with no per-tool containment. The only tool
  exclusions are the headless subagent, scheduling and background-watcher
  (`Monitor`) tools, which exist to keep sessions from ending while they wait on
  background work, not to contain them. The harness raises no permission request
  for those tools (observed, claude-agent-acp 0.70.0), so the exclusion is a
  rule in the session prompt, enforced by the incomplete-session gate, not by
  denial. The shell limits travel as the session request env (no inline
  settings);
- the **container** (`scripts/autonomous`) is the supported runtime and the
  outer boundary. A run that starts outside it MUST log a loud warning naming
  the supported runtime and stating that sessions run with full access and no
  in-tree deny list — and then proceed. The warning MUST NOT be turned into a
  silent default, and it MUST NOT block;
- there is no target-repo pack, and the orchestrator reads exactly one target
  file, under three limits. (1) It reads `.autonomous.toml` from the operator's
  `--target` checkout only — never from a feature worktree, except that `init`
  reads the file it proposed, and the manager `files` it names, from its own
  dedicated worktree, only to validate, build and describe it in the pull
  request body — and nothing else
  under the target configures it, apart from the manager `files` it names (4): session permissions and shell timeouts travel
  on the session request itself, and whatever a target commits under `.claude/`
  besides its Spec Kit skills is the target's own and is not inspected by
  preflight. (2) A start (`shell`, `console`, `release`) against a target
  without the file MUST be refused before any container, network or volume
  exists; `init` is the one command that runs a session for a target without
  the file. (3) The orchestrator MUST NOT write any configuration file into a
  target repo or its worktrees, except through an operator-invoked `init` that
  proposes the file as one commit on a dedicated branch and publishes it as a
  pull request: the orchestrator's publishing step (never the agent's session,
  which holds no publishing credential) pushes only that branch, never with
  force, and opens one pull request whose body is fixed text plus the agent's
  masked closing message; that commit and that pull request are the only
  writes the orchestrator makes into a target. (4) The manager `files` that
  `.autonomous.toml` names are build inputs: the orchestrator copies them
  verbatim into the target image build and hashes their bytes, and MUST NOT
  interpret them. (5) Commands the file declares (`install`, `run`, `setup`)
  run only inside an image build, as root, with no host path mounted, no
  credential and no privilege beyond the build, except the token of a declared
  registry (8), which a build step MAY read as a build secret for that step
  only, verified absent from every image layer; they MUST NOT run in a session
  container or on the host;
- publishing credentials MUST reach only the orchestrator: the host SSH agent
  socket and the read-only host `gh` login are mounted into agent services
  (never the engine sidecar) and never as key material (no `~/.ssh`, no key
  file); orchestrator-session launch environments MUST carry no publishing
  credential;
- a Claude Code session that a human starts interactively in a target repo is
  not an orchestrator session. The orchestrator leaves no file behind for it
  to read, and it stays under the human's own Claude Code permission settings
  and prompts;
- an opt-in **container-engine sidecar** MAY hold elevated privileges, because
  it is a separate container that only the operator creates: through
  `docker = true` in the operator's `.autonomous.toml` (6), the only way to
  create it (the `--docker` option is retired). The agent container MUST NOT gain any privilege,
  capability, device or socket mount for it; the host engine's control socket
  MUST NEVER be mounted into any container; and the engine that sessions
  control MUST run rootless, so that privilege requested through it
  (`--privileged`, `--device`, host namespaces) cannot reach the host. (6) The
  file may switch on only orchestrator-owned capability recipes (`web`,
  `desktop`, `android`, `docker`), and the only start-time effects a recipe may
  have are the rootless engine sidecar (`docker`) and `/dev/kvm` passthrough to
  the agent container (`android`). Apart from (7), the file MUST NOT name a
  device, a privilege, a mount, or recipe content; a recipe's script is part of
  the orchestrator and is read only for a capability the file switches on. (7)
  The file may declare named volumes (`[[volume]]`). The orchestrator creates
  each one as a Docker named volume labelled with the target segment, mounts it
  only into agent services (never the engine sidecar), at a validated container
  path that is not a protected path (the target repository, the state root, the
  orchestrator source and install, the agent configuration), and never as a
  host path or bind mount. A volume entry may set only non-reserved variables
  and `PATH` directories inside its own path. (8) The file may declare package
  registries (`[[registry]]`: `name`, `ecosystem`, `url`, optional `scope`; not
  the image registry of the published images) and MUST NOT carry a credential
  for one, in any key or in the URL. A registry's token comes only from the host
  variable `AUTONOMOUS_REGISTRY_TOKEN_<NAME>`. It reaches agent services and
  every orchestrator session, never the engine sidecar, and is masked wherever
  the orchestrator records session text. Apart from the agent CLI's own
  authentication, registry tokens are the only credential class a session
  receives. `init`'s proof build is the start's own build, run on a file an
  agent wrote and no human has reviewed: it hands the declared tokens to those
  steps (accepted; the layer scan still applies) and prints one line per
  variable it hands over;
- a session's environment is fixed. An orchestrator-built image MUST NOT give
  the session user any privilege escalation (no passwordless `sudo`, no setuid
  helper added for it). A session's environment is exactly what the operator's
  `.autonomous.toml` declares and the image built from it; a session MUST NOT be
  offered a way to install system packages or toolchains. A change to the
  environment is made in that file; in a feature branch it takes effect after
  the change is merged and the orchestrator restarted. "The environment" is the
  system packages, toolchains and declared capabilities of the image.
  Installing the project's own declared dependencies into the worktree from its
  committed manifest and lockfile is not an environment change; a new project
  dependency MUST be recorded there in the feature branch. A session's launch
  environment MUST NOT carry the orchestrator's own runtime variables (`MIX_ENV`,
  `MIX_ARCHIVES`, `PHX_SERVER`, `ROOTDIR`, `BINDIR`, `EMU`, `PROGNAME`, `RELEASE_*`)
  unless the target declares them in `.autonomous.toml`;
- the correctness gates (branch drift, artifact substance, incomplete
  session, analyze, clarify) and the session deadlines are not containment.
  They are unaffected by this principle.

Rationale: The orchestrator executes model-authored actions against real
repos, so it needs a real boundary — and an in-tree deny list was never one.
It blocked legitimate work (fetching documentation, reaching a sibling
directory, pushing a branch), hit attended human sessions, and still left the
host exposed to anything the list did not name. 7.0.0 moves the boundary to
where it can actually hold: the container, which bounds the filesystem, the
network identity and the privileges of every session uniformly. Two profiles
meant two sets of rules to keep correct, a resume lock, and a visibility
obligation on every surface; one behaviour plus a loud non-container warning
is simpler and tells the operator the truth about where the boundary is.

### IV. Cost Transparency; Drain, Don't Kill

Cost MUST be measured for every phase attempt — reported spend preferred, then
tokens times the configured per-model price, the per-phase estimate only when
neither is available, and every figure labelled with its source — and
rolled up per feature and per run in the `Ledger` cost accumulator. Cost MUST
be shown on every operator surface that describes a run (Principle VII). Cost
MUST NOT gate any work: no phase, chunk, remediation attempt, clarify wait or
release may halt, drain, refuse or fail because of accumulated spend.

When work must stop for any other reason — a superseding run, or a store that
can no longer record state — the system MUST drain, not kill: no new work is
released, and an in-flight session finishes (or reaches its own deadline)
before the feature stops between phases.

Rationale: A spend cap that halts mid-backlog turned out to cost more than it
saved: it stopped runs an attended operator had already decided to pay for,
and the partial work it preserved still had to be resumed by hand. What the
operator needs is an honest, always-visible figure, recorded from real
reported spend. Draining rather than killing is kept because its reason
stands independent of cost: killing a live session mid-write orphans the CLI
and corrupts the worktree.

### V. Human-in-the-Loop Escalation

The pipeline MUST NOT fabricate resolution of ambiguity or of a quality
failure. The clarify gate MUST escalate a feature to `:escalated` on an
unresolved `## NEEDS HUMAN` marker in `spec.md`, except where a run has opted
into the **interactive clarify** wait below. That wait asks the human sooner;
it does not resolve anything without one.

The escalation is not limited to clarify. After every implement, converge and
remediation session, an unresolved `## NEEDS HUMAN` section in this feature's
`spec.md` (for a bugfix feature: after every assess, fix and test session, in the
current attempt's `needs-human.md`) MUST escalate the feature to `:escalated`, naming what the section
names (a missing dependency of the fixed environment is the expected case). The
orchestrator MUST NOT edit or clear that section; only a session or a human does.
The interactive-clarify wait below stays clarify-only.

A run MAY opt into **interactive clarify**. Instead of escalating, the gate then
puts the feature into a non-terminal `:awaiting_answers` state and asks a human
operator the open questions, subject to all of:

- it is switchable per run, **off by default**, and a run with it off MUST
  behave byte-identically to the unconditional escalation above;
- only a human answer may resolve the questions. The answers are fed back to
  the clarify reviewer as authoritative operator input, the gate is evaluated
  again on the re-run, and no default, timeout, model judgement, or absent
  answer may stand in for them;
- it is bounded by a per-run answer timeout and a per-run limit on question
  rounds, both recorded with the run;
- every exit from the wait that is not a human answer MUST fall back to the
  unconditional escalation exactly, with a recorded reason naming the exit.
  Those exits are: timeout, exhausted rounds, a supersession drain, and an
  orchestrator restart;
- while waiting, no model session runs and no cost is reserved or committed
  (Principle IV). The feature still counts as the run's single in-flight
  feature, and its worktree is retained;
- every round is durably recorded: questions, answers or exit, and timestamps.
  Every round is also surfaced on the operator console (Principle VII).

The analyze gate MUST halt to `:halted` on a constitution Critical finding.
Critical is the top of the severity ordering, so **no threshold** may let one
through; the only thing that may is the exhaustion policy below, and only in
the single cell where the auto-remediation loop already spent its attempt
limit on that very finding. The gate MUST escalate to `:escalated` on a High finding
**when the run's configured severity threshold is High or lower** — the same
single threshold that decides when auto-remediation runs. A run configured
with threshold Critical therefore advances past a High finding rather than
diverting it to a human; that is an explicit, recorded operator choice, and
the default threshold (High) preserves the escalation. Lowering the threshold
below High MUST NOT create a terminal state for a severity that has none
(Low and Medium never divert).

A **bounded, pre-gate auto-remediation loop** MAY attempt to fix findings at
or above that same severity threshold before the gate is evaluated, subject to
all of:

- it runs **strictly before** the gate decides, never after — a gate
  diversion is still never retried;
- it is bounded by a per-run attempt limit (1–5, default 2) that MUST NOT be
  exceeded within one feature run;
- on exhaustion the gate decides the outcome from the **final** analyze run
  under the rules above **and the run's exhaustion policy** (below), with a
  recorded reason naming exhausted auto-remediation;
- every attempt and every analyze re-run is cost-accounted (Principle IV) and
  individually recorded;
- it is switchable per run, and disabling it MUST restore fail-fast behaviour
  exactly.

A run additionally chooses an **exhaustion policy**, consulted only at the
moment the loop above exhausts its attempt limit with a residual finding at or
above the threshold:

- ***escalate*** (default) — the gate decides exactly as it does with the loop
  disabled: a residual High escalates and a residual Critical halts,
  byte-identical to 3.0.0.
- ***proceed*** — the gate advances past the residual finding instead of
  diverting it, for that one feature only. The findings advanced past MUST be
  recorded durably (not merely logged) and surfaced to the run's report, the
  operator console, and the feature's pull request body, so the last remaining
  human gate — the PR reviewer — sees exactly what was left unresolved. This
  MUST NOT create a new terminal lifecycle status: the feature still reaches
  `:done` (or an ordinary downstream failure); the advance is an annotation on
  that outcome, never a status of its own.

The policy governs Critical on the same terms as High, with two additional
obligations that MUST hold:

- a Critical MUST NOT be advanced past on the strength of a threshold, an
  absent signal, or a default. Only an exhausted loop plus an explicit
  `proceed` on the run may do it — a run that never enabled auto-remediation,
  never reached its attempt limit, or left the policy at its default MUST
  still halt;
- the record surfaced to the PR reviewer MUST name the advance as a
  constitution violation advanced past, and MUST state that no automated gate
  remains in front of it.

A per-run setting above (interactive clarify, the threshold, the auto-remediation
loop and its attempt limit, the exhaustion policy) MAY be declared once in the
operator's `.autonomous.toml` `[run]` table. Such a value counts as an explicit,
per-run choice because it is captured into the run record at start with its
source (`file`) and shown on every surface that describes the run. A built-in
default is never an explicit choice: interactive clarify stays off and the
exhaustion policy stays *escalate* unless a run option or the file sets them.

The harness a session runs on is a per-run setting of the same kind: `run.harness.default`
and `run.harness.<key>` in the same table, or the `harness` run option, route each phase
and each non-phase session to a harness described under `priv/harnesses/`. A route is
captured into the run record with its source and shown on every surface that describes the
run; a route absent everywhere resolves to the built-in default harness, which is not an
explicit choice.

A **bugfix** feature (feature 070) replaces the spec-driven gates with its own,
each decided from the attempt's committed reports:

- an assessment with verdict `invalid`, or with any open
  `[NEEDS CLARIFICATION]` marker, MUST escalate before any source change;
- a review session (the human stand-in, a session distinct from assess) MUST
  approve the assessment before fix runs. A reject and a fix that reports the
  assessment was wrong start a **reassessment** (and, below, so does a test
  result that is not a `verified`): the failed attempt's source changes are
  reverted and assess runs again with that evidence. The reassessment sits below the review gate the way
  auto-remediation sits below the analyze gate; it is bounded by a per-run attempt
  limit (1–5, default 2), every attempt is recorded, and the attempt that reaches
  the limit MUST escalate. That escalation is the gate's diversion and is never
  retried past the human;
- a test result that is not a `verified` backed by passing reproduction,
  new-test and regression checks starts a reassessment, except: when the only
  non-passing checks are tests the fix itself added or changed (confirmed
  against the attempt's own changes) and the report states the assessment
  holds, `fix` runs again in the same attempt without revert, bounded per
  attempt by a per-run re-fix limit (0–3, default 1; 0 restores the
  reassessment exactly). A re-fix never consumes an attempt and is recorded
  with the attempt;
- a fix reporting `partial` or `not-applied` without asking for reassessment
  MUST escalate;
- a bugfix feature MUST NOT reach `:done` without a confirmed `verified` result,
  except where the run has opted into **verify after merge** (off by default):
  reproduction and regression passed in session, every other non-passing check
  is deferred under a fixed post-merge category, and no deferral blames
  something the declared environment provides. The deferred checks MUST be
  recorded durably and surfaced to the run report, the console and the PR body
  as a checklist; this is a decoration on `:done`, never a status of its own.

Every ended attempt's cause MUST be recorded durably and shown on every surface
that shows the attempt.

Escalated and halted features MUST retain their worktree for post-mortem;
only `:done` features remove it. A human resolution path (`resolve/1`) MUST
let a feature re-run on its existing branch.

Rationale: Autonomy has bounds. Materially ambiguous specs and constitution
violations are human decisions; encoding them as automatic pass-throughs would
ship wrong or non-compliant work at machine speed. A bounded, fully-recorded,
switchable pre-gate remediation loop does not relax that bound — it only
delays a still-mandatory human handoff by a capped number of self-fix
attempts, and restores today's exact behaviour when disabled.

Making the gate threshold-governed *does* relax it, deliberately and only for
High: one knob now answers one question — "how severe must a finding be before
a human is involved?" — instead of splitting that answer between a remediation
threshold and a separate hardcoded gate. Thresholds still cannot reach
Critical, because Critical is the ceiling of that ordering: raising the
threshold to Critical is a recorded, per-run decision to accept High findings
automatically, and it never touches the Critical branch.

The exhaustion policy relaxes the gate a second, narrower way, bounded to the
single cell where the loop already tried and failed: attempts spent, finding
still present, at or above threshold. Choosing *proceed* is a recorded,
per-run decision to let such a feature finish unattended rather than stall an
entire backlog run on one stubborn, non-mechanically-fixable finding;
operators who want the unconditional guarantee keep the default (*escalate*).
The compensating control — record and surface to the PR reviewer — is not
optional cosmetic detail: it is what keeps *proceed* from silently shipping
unreviewed work, the exact failure mode this principle exists to prevent.

4.0.0 extends that same cell to Critical, which 3.0.0 had held absolute. The
argument for the old bound was that no configuration should ship a
constitution violation unattended; the argument against it, from live
operation, is that the loop already *remediates* Criticals at every threshold
and only the post-exhaustion gate was fixed — so an operator who had
deliberately accepted "advance and let the PR reviewer decide" for High had no
way to express the same judgment for a Critical the loop demonstrably could
not fix, and lost the whole run to it. The relaxation is deliberately the
narrowest one that answers this: it is unreachable without an enabled loop, a
spent attempt limit, and an explicit non-default policy, it never changes a
lifecycle status, and it hands the reviewer a note that says in plain words
that a constitution violation was advanced past and that nothing automated
stands in front of it. "Unattended" is precisely what it must never become —
the advance is a transfer of the decision to a named human gate, not the
removal of one.

5.0.0 relaxes the clarify escalation in the opposite direction from the analyze
relaxations. It does not remove a human. It asks the human sooner, inside the
run. In live operation most `## NEEDS HUMAN` escalations are plain questions an
attended operator can answer in a minute. Parking the whole run to wait for a
later resume, which re-runs the same reviewer with those same answers, cost
hours of wall clock and bought no extra safety. The wait is bounded, costs
nothing while idle, and falls back to the old escalation on every exit that is
not an answer. So the old guarantee still holds in its essential form:
ambiguity is never resolved without a human.

### VI. Idiomatic Elixir/OTP & Functional Design

Code MUST be written in the functional, process-oriented idiom of the BEAM, not
an imperative style transliterated into Elixir:

- **Immutability & pure transforms.** Data is immutable; logic MUST be expressed
  as pure transformations over data (`|>` pipelines, comprehensions, `Enum`/
  `Stream`), with side effects pushed to the edges. Pure decision logic MUST NOT
  be entangled with process state or I/O (this operationalizes Principle I).
- **Pattern matching over conditionals.** Prefer pattern matching, multi-clause
  functions, and guards to nested `if`/`cond`. Destructure at the function head.
- **`with` for happy-path pipelines.** Chained fallible steps SHOULD use `with`;
  functions that can fail MUST return tagged tuples (`{:ok, _}` / `{:error, _}`).
  Raising is reserved for programmer error and boundary violations (Principle II),
  not for expected control flow. A public function's contract (bang vs. tuple)
  MUST be consistent and explicit.
- **"Let it crash" under supervision.** Processes MUST run under a supervision
  tree with an intentional restart strategy; do not defensively rescue what a
  supervisor should restart. Choose the right OTP abstraction for the job —
  `GenServer` for stateful serialization, `Task`/`Task.Supervisor` for
  concurrent one-shot work, `Registry` for process lookup — and document any
  deliberate deviation (as the Coordinator-vs-Jido-agent choice already is).
- **Process state ≠ business logic.** A `GenServer` MUST stay a thin shell:
  message handling and state custody only, delegating decisions to pure functions
  so they remain testable without the process (e.g. `Ledger`/`Release`/`Pipeline`).
- **No blocking the scheduler.** Long or blocking work MUST NOT run inside a
  `GenServer` callback that other callers await; offload it (Task, dedicated
  process) so the owning process stays responsive.
- **Typespecs & Credo.** Public functions on core modules MUST carry `@spec`, and
  `mix format` is mandatory. Compiler warnings are build failures (see Quality &
  Test Discipline); Credo, where configured, MUST pass clean.

Rationale: This project *is* a BEAM control plane; its reliability, testability,
and cost guarantees rest on OTP supervision and pure-core separation. Idiomatic
functional/OTP design is what makes Principles I–V mechanically enforceable
rather than aspirational.

### VII. Operator Surfaces Tell the Truth

Every operator-facing surface — the LiveView console, any future dashboard, any
report rendered for a human — MUST obey the design contract in
`docs/design-constitution.md`, which is normative by reference and versioned with
this constitution. Its load-bearing rules:

- **The operator is watching a machine, not browsing a site.** Density,
  legibility at a glance, and truthfulness take precedence over whitespace and
  delight. Consumer-web tropes — hero sections, marketing gradients, decorative
  illustration, emoji, marketing copy — are prohibited.
- **State is the content.** Every view MUST answer "what is happening right now"
  above the fold: status, progress, and spend are primary; chrome is secondary.
  Global run state — run state, subject, run spend — MUST persist on every
  view. Spend is a plain figure: no surface may show a budget, limit or
  breaker the system does not have (Principle IV).
- **The UI speaks the system's vocabulary.** Labels MUST use the real
  identifiers an operator would type — function names (`resume/2`), atoms
  (`:escalated`), paths (`checkpoint.json`), config keys
  (`auto_remediation_threshold`). Renaming a real identifier to a friendlier
  synonym is prohibited.
- **Show the receipt.** Any state a surface asserts MUST be traceable to a
  visible artifact — a path, a transcript, a record ID. Progress, spend, and
  release MUST advance from real recorded state, never from a timer standing in
  for it. This is the display-side companion of the rule that the console is
  never a second source of truth.
- **Machine values are mono; prose is sans.** Anything the machine produced or
  the operator would type MUST render in the mono family; anything written for a
  human MUST render in the sans family. The two roles MUST NOT be mixed, and a
  constrained identifier MUST ellipsize rather than wrap.
- **Status color is semantic, never decorative.** Each run status owns exactly
  one color, used identically in every representation of that state — dot, chip,
  phase pip, node border, timeline rail. A status color MUST NEVER appear on a
  non-status element, and no surface may introduce a second accent hue.
- **Motion means "live."** Animation is permitted only where there is a live
  referent: active work, a streaming transcript, a drawer entering, a scrim
  fading. Animating a resting element, or animating on entry for flourish, is
  prohibited.
- **Recovery paths are visually ranked and consequence-labelled.** Distinct
  recovery paths (`resume/2` vs `resolve/1`, `continue_run/1` vs `end_run/1`)
  MUST NOT collapse into one ambiguous button: the cheapest correct action is
  the primary, the expensive or destructive alternative is a visually
  subordinate control in the same row, and each MUST state its consequence.
  Every override the API accepts (`:from`, `:prompt`) MUST be exposed at the
  point of decision under its real option name, defaulting to what the system
  would choose unaided.
- **Every entity is inspectable, and empty states are status reports.** Clicking
  any row, node, or card MUST open the same detail surface for that entity — one
  entity, one detail view. An empty state MUST state the healthy condition and
  why (`No open escalations`), never issue a call to action.

Rationale: The console is how a human exercises the bounds that Principle V
mandates — an escalation to resolve, a recovery path to choose — and watches
the spend Principle IV makes visible. A surface that renames `:escalated`,
shows a spend limit that does not exist, merges
`resume/2` with `resolve/1`, or animates something that is not actually running
does not merely look wrong: it misinforms the only decision-maker the system
defers to, at the exact moment it defers. Fixing the visual and interaction
contract at constitution level makes "the UI lied" a compliance failure rather
than a matter of taste.

## Technology Stack

The stack below is normative: adding a runtime dependency, a frontend build step,
or a database MUST be justified against these choices and recorded per the
Governance amendment procedure.

**Toolchain.** Elixir `~> 1.20` on OTP 28, pinned to `1.20.2-otp-28` via
`mise.toml`; every command runs through `mise exec --` (Quality & Test
Discipline). Erlang/OTP MAY be mise-managed; when pinned, it lives in
`mise.toml` alongside Elixir (currently `28.5.0.6`).

**Backend (control plane + data plane).**

- **OTP** is the control plane: a per-run `Coordinator` (plain `GenServer`)
  supervises `Task`-based feature runners; `Ledger` is the cost-accumulator
  `GenServer`; the app tree runs `Ledger` + a `Task.Supervisor`.
- **Jido** (`~> 2.2`) provides the agent framework; `jido_harness` (v3, Agent
  Client Protocol) is the data-plane harness; there is no per-provider package.
  It is pinned to a GitHub `main` SHA, NOT on Hex; re-check Hex monthly and bump
  the SHA deliberately (never float to HEAD). Its native process helper needs a
  C/C++ toolchain at build, and the provider's ACP adapter package
  (`claude-agent-acp`) is pinned in the image and guarded equal to the harness
  profile's pin. Harness descriptions
  are data under `priv/harnesses/` (one JSON file per harness, read by the
  orchestrator and by `scripts/target_file.py`); `claude-agent-acp` remains the
  only adapter in the image.
- New backend work MUST prefer OTP primitives already in the tree over new
  external dependencies. Durable run state lives in **Mnesia** — see Persistence
  below. There is no external database service and no ORM (no Ecto).

**Persistence (run state).** All durable run state — runs, features, phase
attempts, checkpoints, escalations, run settings, cost entries, and transcripts —
is held in **Mnesia**, which ships with Erlang/OTP.

- Mnesia MUST NOT be supplemented by an external database service, a Hex
  persistence dependency, or an ORM. It is chosen because it is already in the
  runtime: no new operational surface, no separate process to install or babysit.
- The **conversation file** (`<transcript_root>/conversations/<run>/<feature>/<id>.jsonl`,
  feature 040) is the one permitted durable artifact outside Mnesia. Mnesia
  remains authoritative for whether a conversation was captured and where; the
  file MUST be owner-only (directories `0700`, file `0600`), MUST NOT live inside
  a target repository's working tree, MUST NOT be loaded by any listing, and a
  recorded-but-missing file MUST be reported as missing, never papered over.
  An `init` session (feature 061) has no Mnesia record by design: its
  conversation file lives under the transcript root, owner-only like every
  other, and the path `init` prints is its receipt.
- Deployment is **single-node and machine-local**. Distributed Mnesia,
  replication, and multi-node clustering are out of scope; run state does not
  cross machines.
- The Mnesia directory MUST live under the orchestrator's own machine-global
  root, never inside a target repository's working tree, so recorded state is
  never committed to, or destroyed by, target-repo operations.
- The Erlang **node name** and the Mnesia directory MUST be configured
  explicitly and be stable across restarts — the schema is keyed to both.
  Startup that finds a schema belonging to a different node MUST fail loud
  (Principle II); it MUST NOT silently create an empty schema and present a
  repository as having no history.
- Every state mutation MUST run inside a Mnesia **transaction** — that is what
  makes an update all-or-nothing under interruption and makes parallel feature
  writers safe without new locking (Principle IV's accounting depends on it).
  `:mnesia.dirty_*` MUST NOT be used for writes, nor for any read whose result
  feeds a resume, a gate, or a cost decision; it MAY be used for
  non-authoritative observability reads.
- Per-table storage type MUST be a deliberate, recorded choice. Small, hot
  run-control tables use `disc_copies`. Bulk content — phase transcripts above
  all — MUST use `disc_only_copies` so stored volume does not grow the BEAM
  heap, and MUST NOT be loaded by a history or summary listing. The DETS
  per-table size ceiling that `disc_only_copies` inherits MUST be handled
  explicitly (fragmentation or operator pruning) and MUST NEVER be handled by
  silently dropping or truncating recorded state.
- Schema evolution MUST be explicit and versioned: a recorded schema version
  plus migrations applied at startup, ordered by version. An unrecognized or
  newer-than-known schema version MUST fail loud, never be auto-coerced. A
  migration's usual outcome is a `:mnesia.transform_table` transform; a
  **recorded clean break** MAY instead register a *refusal migration* — an
  ordinary, ordered, versioned entry whose outcome is a loud incompatibility
  error naming the superseded version (Principle II). A clean break MUST be
  recorded in the feature's plan with the reason no transform exists. Neither
  form may silently drop, truncate, or auto-delete recorded state: reclaiming
  an incompatible store is an explicit operator action, never a startup side
  effect.
- Mnesia MUST be started and its schema verified **before** any state consumer
  starts; failure at that point MUST abort startup rather than let a run begin
  spending money it cannot record.
- A run's record MUST be exportable in a format readable without Mnesia.
  Mnesia's own backup facility is an operations tool, not the export contract.
- The pure core MUST NOT depend on Mnesia. Persistence sits behind an explicit
  boundary exactly as the harness does (Principle I), so decision tables and
  pure logic stay unit-testable with no schema and no running node.
- The default test suite MUST NOT depend on a developer's machine-global Mnesia
  directory: tests create and tear down their own schema in a temporary
  directory (Quality & Test Discipline — the default suite stays hermetic).

**Frontend (control-plane console, feature 008).**

- **Phoenix `~> 1.7` + Phoenix LiveView `~> 1.0`** served by **Bandit `~> 1.0`**;
  realtime updates flow over **`phoenix_pubsub`**. Server-rendered LiveView is the
  default; reach for client-side JS only when LiveView genuinely cannot express
  the interaction.
- **No Node/npm build pipeline.** There is deliberately no esbuild, no Tailwind,
  and no bundler: JS is vendored (`priv/static/vendor/…`), CSS is hand-authored
  (`console.css`), and fonts (IBM Plex Sans/Mono) are self-hosted `woff2`. Any
  proposal to introduce a JS build step or a CSS framework MUST clear the
  Governance bar and justify the added toolchain surface.
- The console is an observability/operator surface over run state — it MUST NOT
  become a second source of truth. It reads the persisted run state; that
  persisted state remains authoritative.
- What the console *looks like* and *how it behaves* is governed by Principle VII
  and the Operator Surface Design section below, not by per-feature taste.

## Operator Surface Design

`docs/design-constitution.md` is the authoritative reference for the concrete
values Principle VII enforces: the color tokens (surfaces, borders, four text
steps, the single violet accent, the eight status colors), the two-family type
scale, geometry and spacing, the core component specs (status dot, chip, phase
pips, data table, record block, event feed, timeline, toast, drawer), and the
four permitted keyframes.

- **Precedence.** Principle VII governs; `docs/design-constitution.md` supplies
  the values and component specs; the implementation obeys both. Where the doc
  and an implementation disagree, the doc wins. Where Principle VII and the doc
  disagree, this constitution wins and the doc MUST be corrected.
- **Values live in exactly one place.** Token values are NOT duplicated into this
  constitution, so there is one thing to amend and nothing to drift. Surfaces
  MUST consume the shared token set; a raw hex value, font size, or radius
  hard-coded in a template or component instead of a token is a violation.
- **The doc MUST be committed.** A design contract cited by this constitution
  but absent from the repository is unenforceable (Principle II). Amending the
  doc is an amendment of this constitution's design surface and MUST follow the
  Governance procedure.
- **Reconciling shipped surfaces.** Surfaces that predate this amendment
  (`priv/static/assets/console.css` and the shared components, whose tokens
  diverge from the contract in both name and value) MUST be reconciled by a
  recorded feature. Until then the divergence is a known, recorded debt, not a
  licence to add new divergence: new and redesigned surfaces MUST use the
  contract's token set. Any divergence kept deliberately MUST be recorded in that
  feature's Complexity Tracking with the reason, per Governance.
- **Feature-local design contracts are subordinate.** A prior per-feature design
  contract (e.g. `specs/011-control-plane-ui-redesign/contracts/design-system.md`)
  remains an accurate historical record of what that feature shipped and MUST NOT
  be retroactively rewritten, but it no longer governs. New work cites
  `docs/design-constitution.md`.
- **The prohibitions are absolute.** Never: light backgrounds · a second accent
  hue · background gradients · emoji · decorative illustration · marketing copy ·
  centered body text · type below the doc's floor · pure `#000` or `#fff` · a
  status color used decoratively · a friendly rename of a real system identifier ·
  a destructive action styled identically to a safe one · animation without a
  live referent.

## Quality & Test Discipline

- All Elixir commands MUST run through mise (`mise exec -- …`); the pinned
  toolchain is `1.20.2-otp-28` per `mise.toml`, and the bare PATH is stale.
- `warnings_as_errors` is ON: a compiler warning is a build failure and MUST be
  fixed, not suppressed.
- The pure core MUST hold test coverage above 90%. Release and drain logic
  MUST be tested through injected seams (e.g. the `:runner` seam) with no CLI or
  worktree dependency.
- Real-harness and out-of-tree side effects MUST sit behind opt-in
  (`--include integration`) so the default suite stays hermetic.

## Development Workflow

- Work is spec-driven and feature-by-feature through the Spec Kit loop:
  `specify → clarify → plan → tasks → analyze → implement → converge`. A
  single-spec feature MAY instead run the bugfix workflow
  `assess → review → fix → test` (Principle V), driven by Spec Kit's `bug`
  extension.
- The clarify gate (human stand-in) and the deterministic analyze gate are
  mandatory quality gates, and for a bugfix feature the review gate (human
  stand-in) and the verification gate are; the bounded reassessment below the
  review gate and the bounded re-fix below the verification gate (Principle V)
  are not retries past them; a phase MAY auto-retry a transient failure, but a gate
  diversion (`:escalated` / `:halted`) MUST NOT be retried past the human. A
  clarify re-run carrying a human's answers from an interactive clarify round
  (Principle V) is the human's resolution, not a retry past them.
- Each feature runs in its own git worktree on a `feature/NNN-slug` branch, one
  feature at a time; the committed `.specify/` scaffold and the integration
  directory of each routed harness (`.claude/skills` for Claude Code) MUST travel
  into each worktree, the orchestrator adds no file of its own to it, and
  `specify init` MUST NEVER be run inside a worktree.
- Each feature's specification and plan under `specs/NNN-*/` are the source
  of truth for that feature's scope, sequencing, and exit criteria.

## Governance

This constitution supersedes ad-hoc practice for the autonomous
control plane and its enforcement pack. Amendments MUST be committed with a Sync
Impact Report (prepended to this file) and a semantic version bump: MAJOR for a
backward-incompatible governance or principle change, MINOR for a new principle
or materially expanded section, PATCH for clarifications. Any deviation from a
principle MUST be recorded in the plan's Complexity Tracking with the need and
the rejected simpler alternative — as the deliberate Coordinator-vs-Jido-agent
deviation already is. Reviews and PRs MUST verify compliance with these
principles; the constitution and the feature plans together are the
runtime guidance for autonomous and human contributors alike.

**Version**: 19.0.0 | **Ratified**: 2026-07-11 | **Last Amended**: 2026-12-20
