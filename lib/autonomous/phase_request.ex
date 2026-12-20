defmodule Autonomous.PhaseRequest do
  @moduledoc """
  Pure builder: `(feature, phase)` → `%Autonomous.SessionRequest{}`.

  Keeps request construction side-effect free (no IO, no CLI) so it is fully
  unit-testable. The prompt invokes the Spec Kit command by its **slash name**
  and lets the CLI's own discovery resolve it — paths to prompt files are never
  hardcoded (they moved between Spec Kit 0.9 → 0.12). Phases without a native
  Spec Kit command (`clarify` reviewer, `converge`) use the versioned prompt
  packs in `priv/prompts/`.

  The request carries no permission, tool-list, turn-limit or settings field (065):
  the v3 harness has none of them. Every session runs unattended; the orchestrator
  answers permission requests (`Autonomous.Harness.Permission`) and the container
  (`scripts/autonomous`) is the outer boundary. The shell timeouts and the session
  `PATH` travel in `SessionRequest.env`, and so does the 068 overlay that unsets the
  orchestrator-only variables (`Autonomous.SessionEnv`: `MIX_ENV`, `RELEASE_*`, ...) a target
  does not declare (`false` value = unset). Options `:declared_env` and `:vm_env_names` are
  test seams for that overlay.
  """

  alias Autonomous.{
    BugDir,
    Capability,
    CapabilityNote,
    Config,
    ContainerEngine,
    Feature,
    HarnessCatalog,
    HarnessDescription,
    Layout,
    Prompts,
    SessionEnv,
    SessionPath,
    SessionRequest,
    ShellTimeouts,
    Worktree
  }

  alias Autonomous.TaskPlan.TaskPhase

  @bugfix_phases Autonomous.Pipeline.phases(:bugfix)
  # The bugfix phases that build and run the target (review only reads).
  @bugfix_run_phases @bugfix_phases -- [:review]

  @doc """
  Build the RunRequest for `feature` at `phase`.

  Options:
    * `:cwd` — working directory (defaults to `Config.repo/0`; in a real run this
      is the feature worktree, supplied by the runner in Phase 3).
    * `:resume_prompt` — operator's free-text guidance for a resumed phase;
      appended as a trailing section to the built prompt. `nil`/blank = no-op.
    * `:layout` — the run's resolved `%Layout{}` (FR-011), used to resolve the
      **worktree-relative** breakdown ref (`Layout.in_repo_rel/1` — resolves
      analyze finding I1). `nil` (tests, non-layout callers) falls back to
      `Config.breakdown_dir/0`, the pre-012 flat layout.
    * `:scope` — a `ChunkScope.t()` (015), honoured **only** at `phase ==
      :implement`: appends a task-phase or sweep scoping block to the bare
      `/speckit-implement` prompt (contracts/chunk_session.md §1). `nil`/absent,
      or any non-`:implement` phase leaves the prompt byte-identical to
      today (SC-005); `:whole_list` and the scoped blocks gain the 032 headless rule.
    * `:clarify_answers` — (029) the rendered "Operator answers" block for a
      clarify re-run, appended after `:resume_prompt`'s section so both may
      appear (contracts/needs-human-format.md Answer-folding instruction).
      `nil`/absent leaves the prompt byte-identical to today (FR-002).
    * `:background_retry` — (032) list of command strings a previous session left
      backgrounded. A non-empty list appends a corrective "Retry note" as the
      **last** prompt block; `nil`/`[]` leaves the prompt byte-identical
      (contracts/prompt-and-tools.md §2).
    * `:deadline_ms` — (032) the wall-clock deadline `PhaseSession.reduce/2` will
      enforce for this session; the Bash timeouts are derived from it
      (`ShellTimeouts.for_deadline/1`). Defaults to `Config.phase_timeout/0`.
    * `:container_engine` — (046) boolean, default `ContainerEngine.advertised?/0`.
      `true` appends the container-engine note to the `:implement` and `:converge`
      prompts, right after the fixed-environment note (before resume/clarify/background-
      retry). `false` leaves the request byte-identical to pre-046. The launch env
      never changes: sessions inherit `DOCKER_HOST` from the container.
    * `:capabilities` — (067) `%DeclaredEnvironment.Capabilities{}` or `nil`, default
      `Capability.declared/0`. With a capability on, `:implement`, `:converge` and remediation
      prompts carry the capability note right after the fixed-environment note; `nil` or
      all-off adds nothing.
    * `:harness` — (066) the catalog name of the harness the session runs on (default: the
      built-in default). The skill invocation, the tool words of every prompt pack and the
      default model come from its description; the request carries it as `harness`.
    * `:bugfix_attempt` — (070) the attempt of a bugfix phase (default 1): it names the report
      directory and the slug the command is given.
    * `:evidence` — (070) earlier attempts' report paths, listed for `:assess`; `[]` (default)
      adds nothing.
    * `:bugfix_refix` — (072) the re-fix of the attempt this `fix` session is (default 0): from 1
      the session also gets the re-fix evidence block naming the archived reports.
    * `:bugfix_max_refixes` — (072) the run's re-fix bound (default 0 here: no marker or test-file
      fragment); `:bugfix_accept_deferred` — (072) whether `test` is told it may defer a check
      (default `false`). With both off every bugfix prompt is byte-identical to 071.
    * `:now` — (071) the `DateTime` the session's time budget is counted from (default
      `DateTime.utc_now/0`); tests pin it. Every prompt ends with the budget block
      (`priv/prompts/session_budget.md`), computed from the resolved `:deadline_ms`.
  """
  @spec build(Feature.t(), atom(), keyword()) :: SessionRequest.t()
  def build(%Feature{} = feature, phase, opts \\ []) when is_atom(phase) do
    layout = Keyword.get(opts, :layout)
    container_engine = Keyword.get_lazy(opts, :container_engine, &ContainerEngine.advertised?/0)
    harness = harness(opts)
    attempt = Keyword.get(opts, :bugfix_attempt) || 1

    SessionRequest.new!(
      prompt:
        feature
        |> phase_prompt(phase, layout, harness, attempt, Keyword.get(opts, :evidence, []))
        |> apply_scope(phase, Keyword.get(opts, :scope), harness)
        |> append_fixed_environment(phase)
        |> append_bugfix_environment(feature, phase, attempt)
        |> append_capabilities(phase, capabilities(opts), container_engine)
        |> append_container_engine(phase, container_engine)
        |> append_bugfix_routing(feature, phase, attempt, opts)
        |> append_attachments(feature, phase, harness)
        |> append_issue(feature, phase)
        |> append_resume_prompt(Keyword.get(opts, :resume_prompt))
        |> append_clarify_answers(Keyword.get(opts, :clarify_answers))
        |> append_background_retry(Keyword.get(opts, :background_retry))
        |> append_session_budget(opts),
      cwd: Keyword.get(opts, :cwd, Config.repo()),
      model: Config.model_for(phase, harness),
      env: session_env(opts),
      deadline_ms: deadline_ms(opts),
      phase: phase,
      harness: harness
    )
  end

  @doc """
  Build the RunRequest for a pre-phase remediation step (feature 013) — a
  discrete, write-capable execution that runs **before** the target phase on
  resume, distinct from `build/3`'s per-phase prompts.

  Options:
    * `:cwd` — the feature worktree (defaults to `Config.repo/0`).
    * `:layout` — the run's resolved `%Layout{}`, for the worktree-relative
      breakdown ref (same as `build/3`).
    * `:prompt` — the operator's verbatim remediation instruction, appended
      after a short framing header.
    * `:deadline_ms` — (032) same as `build/3`.
    * `:harness` — (066) same as `build/3`.
    * `:now` — (071) same as `build/3`.

  Always a fresh session, like every phase.
  """
  @spec build_remediation(Feature.t(), String.t(), keyword()) :: SessionRequest.t()
  def build_remediation(%Feature{} = feature, model, opts \\ []) when is_binary(model) do
    layout = Keyword.get(opts, :layout)
    harness = harness(opts)

    SessionRequest.new!(
      prompt:
        remediation_prompt(feature, layout, Keyword.get(opts, :prompt))
        |> append_fixed_environment(:remediation)
        |> append_capabilities(:remediation, capabilities(opts), false)
        |> append_attachments(feature, :remediation, harness)
        |> append_issue(feature, :remediation)
        |> append_session_budget(opts),
      cwd: Keyword.get(opts, :cwd, Config.repo()),
      model: model,
      env: session_env(opts),
      deadline_ms: deadline_ms(opts),
      phase: :remediation,
      harness: harness
    )
  end

  @doc """
  Build the RunRequest for an `init` session (feature 061): an agent writes the
  first `.autonomous.toml` in a dedicated worktree. Pure; the prompt is the
  static `init` pack plus the embedded schema, with nothing derived from the
  target (FR-007).

  Options: `:cwd` (the init worktree, required), `:attempt` (1 or 2, default 1),
  `:fork` and `:feedback` (required on attempt 2: the fork sha and the failed
  check's text, the only variable content of any `init` prompt),
  `:deadline_ms` and `:now` (as `build/3`).

  The model is the `:model` option (`init --model`, 066), else `Config.model_for(:init, harness)`
  — never read from the target file. `:harness` selects the harness (`init --harness`). Every
  attempt is a fresh session. The fixed-environment and container-engine notes are
  not appended.
  """
  @spec build_init(keyword()) :: SessionRequest.t()
  def build_init(opts) when is_list(opts) do
    cwd = Keyword.fetch!(opts, :cwd)
    harness = harness(opts)

    SessionRequest.new!(
      prompt:
        opts |> Keyword.get(:attempt, 1) |> init_prompt(opts) |> append_session_budget(opts),
      cwd: cwd,
      model: Keyword.get(opts, :model) || Config.model_for(:init, harness),
      env: session_env(opts),
      deadline_ms: deadline_ms(opts),
      phase: :init,
      harness: harness
    )
  end

  defp init_prompt(1, opts) do
    Prompts.load("init") <>
      "\n\n---\n" <> Prompts.load("init_schema") <> headless_rule(harness(opts))
  end

  # Attempt 2 is attempt 1's prompt plus the retry text. `{{FORK}}` goes in first so the
  # feedback (which may hold any text) is never itself substituted.
  defp init_prompt(2, opts) do
    fork = Keyword.fetch!(opts, :fork)
    feedback = Keyword.fetch!(opts, :feedback)

    retry =
      Prompts.load("init_retry")
      |> String.replace("{{FORK}}", fn _ -> fork end)
      |> String.replace("{{FEEDBACK}}", fn _ -> fenced(feedback) end)

    init_prompt(1, opts) <> "\n\n---\n" <> retry
  end

  # A fence longer than any backtick run in the text, so the block cannot be closed early.
  defp fenced(text) do
    text = String.trim_trailing(text, "\n")

    longest =
      ~r/`+/
      |> Regex.scan(text)
      |> Enum.map(fn [run] -> String.length(run) end)
      |> Enum.max(fn -> 0 end)

    fence = String.duplicate("`", max(3, longest + 1))
    fence <> "\n" <> text <> "\n" <> fence
  end

  # The catalog name of the harness a request is built for (066).
  defp harness(opts), do: Keyword.get(opts, :harness) || HarnessCatalog.default_name()

  # The skill invocation of `command` for `harness`: the description's template.
  defp invoke(harness, command),
    do: harness |> HarnessCatalog.fetch!() |> HarnessDescription.invocation(command)

  defp deadline_ms(opts), do: Keyword.get(opts, :deadline_ms) || Config.phase_timeout()

  # 032: the Bash timeouts derive from the session's own deadline (`ShellTimeouts`) and
  # travel in the request env (065: the v3 harness has no inline `--settings`; whether the
  # env wins over a target's `.claude/settings.json` `env` is a recorded limit, Q4).
  # Never a publishing, declared-env or run-defaults variable.
  defp session_env(opts) do
    opts
    |> deadline_ms()
    |> ShellTimeouts.for_deadline()
    |> put_path()
    |> Map.merge(isolation_overlay(opts))
  end

  # 068 — orchestrator-only variables are unset in every session unless the target declares them.
  defp isolation_overlay(opts) do
    SessionEnv.overlay(
      Keyword.get_lazy(opts, :vm_env_names, fn -> Map.keys(System.get_env()) end),
      Keyword.get_lazy(opts, :declared_env, &SessionEnv.declared/0)
    )
  end

  # 053 — declared volume dirs and the target image's manager `path` go first in every
  # session. The VM re-prepends its own dirs to the inherited `PATH`, so only the launch env
  # can put them ahead (contracts/session-path.md). Neither variable set: no `PATH` key.
  defp put_path(env) do
    vars =
      Map.new(~w(AUTONOMOUS_VOLUME_PATH AUTONOMOUS_TARGET_PATH PATH), &{&1, System.get_env(&1)})

    case SessionPath.prefixed(vars) do
      nil -> env
      path -> Map.put(env, "PATH", path)
    end
  end

  defp remediation_prompt(feature, layout, prompt) do
    "Remediation for feature #{feature.id} (#{feature.slug}), " <>
      "#{breakdown_ref(feature, layout)}.\n\n---\n" <> (prompt || "")
  end

  # ---- prompt assembly ----------------------------------------------------

  defp phase_prompt(feature, phase, layout, harness, attempt, evidence)
       when phase in @bugfix_phases,
       do: bug_prompt(feature, phase, layout, harness, attempt, evidence)

  defp phase_prompt(feature, phase, layout, harness, _attempt, _evidence),
    do: prompt(feature, phase, layout, harness)

  # 070: the upstream bug commands are given the slug, so both sides agree on the report
  # directory; `review` has no upstream command and runs from its own pack.
  defp bug_prompt(feature, phase, layout, harness, attempt, evidence) do
    slug = BugDir.slug(feature, attempt)

    pack =
      "bug_#{phase}"
      |> Prompts.render(harness)
      |> String.replace("{{REPORT_DIR}}", BugDir.path(feature, attempt))
      |> String.replace("{{REPORT}}", breakdown_ref(feature, layout))
      |> String.replace("{{SLUG}}", slug)
      |> String.trim_trailing()

    head =
      if phase == :review,
        do: "",
        else: "#{invoke(harness, "bug-#{phase}")} slug=#{slug}\n\n"

    head <>
      pack <>
      evidence_block(phase, evidence) <>
      draft_block(feature, phase, attempt) <> headless_rule(harness)
  end

  # 071 (FR-015): a bug-fix phase writes a draft of its report early, so a session stopped
  # at its end time leaves evidence. Never for `analyze` (read-only, reports in its final
  # message — research R9); the deadline gate never reads a draft as a pass.
  defp draft_block(feature, phase, attempt) do
    "\n\n" <>
      (Prompts.load("report_draft")
       |> String.replace(
         "{{REPORT_FILE}}",
         BugDir.file(feature, attempt, BugDir.report_kind(phase))
       )
       |> String.trim_trailing())
  end

  defp evidence_block(:assess, [_ | _] = paths) do
    list = Enum.map_join(paths, "\n", &"- `#{&1}`")

    "\n\n" <>
      String.trim_trailing(String.replace(Prompts.load("bug_evidence"), "{{LIST}}", list))
  end

  defp evidence_block(_phase, _paths), do: ""

  # Pins SPECIFY_FEATURE_DIRECTORY to specs/<id>-<slug> — the exact slug the
  # worktree's branch (feature/<id>-<slug>) already carries — so specify's own
  # short-name generation can never pick a *different* spec-dir slug than the
  # branch. Left to its own heuristic, Claude may condense a description into a
  # shorter/different slug (e.g. "list-all-previous-polls-result" vs
  # "list-polls-results"); every later phase (plan/tasks/analyze/implement) is a
  # bare slash command with no feature-specific text, resolved by the CLI via
  # feature.json/branch-name — a divergent spec dir silently orphans it, so
  # spec.md gets written but plan/tasks/implementation never do (see
  # specs/001-single-spec-run — manual validation caught this in production).
  defp prompt(feature, :specify, layout, harness) do
    "#{invoke(harness, :specify)} Implement the feature specified in #{breakdown_ref(feature, layout)} " <>
      "(id #{feature.id}, #{feature.slug}). Use SPECIFY_FEATURE_DIRECTORY=specs/#{Feature.spec_id(feature)}-#{feature.slug}. " <>
      "Use GIT_BRANCH_NAME=#{Worktree.branch_name(feature)} — that branch already exists and is " <>
      "checked out: reuse it (allow existing branch); never create or switch to another branch. " <>
      "Follow the constitution."
  end

  defp prompt(feature, :clarify, layout, _harness) do
    Prompts.load("clarify") <>
      "\n\n---\nFeature under review: #{feature.id} #{feature.slug} " <>
      "(#{breakdown_ref(feature, layout)})."
  end

  # The slash command alone is not a contract. `setup-plan.sh` puts the template
  # on disk before the model does anything, so a session that ends its turn
  # early — classically, having dispatched background subagents — leaves a file
  # that looks like output and contains no plan. `priv/prompts/plan.md` states
  # the completion conditions and names the gates that will check them.
  defp prompt(feature, :plan, _layout, harness) do
    case Config.plan_stack() do
      [] ->
        "#{invoke(harness, :plan)}\n\n" <> Prompts.load("plan")

      stack ->
        "#{invoke(harness, :plan)} Preferred stack: #{Enum.join(stack, ", ")}. " <>
          feature_tag(feature) <> "\n\n" <> Prompts.load("plan")
    end
  end

  defp prompt(_feature, :tasks, _layout, harness), do: invoke(harness, :tasks)

  defp prompt(_feature, :analyze, _layout, harness),
    do: "#{invoke(harness, :analyze)}\n\n" <> Prompts.load("analyze")

  defp prompt(_feature, :implement, _layout, harness), do: invoke(harness, :implement)

  defp prompt(feature, :converge, _layout, harness),
    do: Prompts.load("converge") <> headless_rule(harness) <> "\n\n" <> feature_tag(feature)

  defp prompt(feature, :describe, layout, harness) do
    Prompts.render("describe", harness) <>
      "\n\n---\nFeature just built: #{feature.id} #{feature.slug} " <>
      "(#{breakdown_ref(feature, layout)})."
  end

  defp prompt(_feature, phase, _layout, _harness) do
    raise ArgumentError, "no prompt defined for phase #{inspect(phase)}"
  end

  # `:scope` is honoured only for `:implement` — every other phase's prompt is
  # untouched regardless of what (if anything) a caller passes. `:whole_list`
  # and `nil` (the FR-004 fallback / absent-option case) are also no-ops, so
  # the built prompt stays byte-identical to today's bare `/speckit-implement`
  # (SC-005).
  defp apply_scope(prompt, :implement, {:task_phase, %TaskPhase{} = tp}, harness),
    do: prompt <> task_phase_block(tp) <> headless_rule(harness)

  defp apply_scope(prompt, :implement, {:sweep, tasks}, harness),
    do: prompt <> sweep_block(tasks) <> headless_rule(harness)

  defp apply_scope(prompt, :implement, :whole_list, harness), do: prompt <> headless_rule(harness)
  defp apply_scope(prompt, _phase, _scope, _harness), do: prompt

  # The "[X] immediately, do not batch" clause is load-bearing, not style:
  # `ChunkRunner` measures progress purely as the checked-task count moving
  # (`TaskPlan.completed_tasks/1` before vs after), and an `error_max_turns`
  # kill lands *before* any end-of-session bookkeeping. A session that batches
  # its ticks therefore reports zero progress no matter how much code it wrote,
  # and two such sessions in a row trip `{:stuck_task_phase, …}` on a
  # task-phase that was in fact advancing.
  defp task_phase_block(%TaskPhase{number: number, title: title}) do
    "\n\n---\n" <>
      "Implement ONLY the tasks in \"Phase #{number}: #{title}\" of tasks.md.\n" <>
      "Do NOT start, plan, or edit files for tasks belonging to any other phase.\n" <>
      "Mark each task as [X] in tasks.md immediately as you complete it — do not\n" <>
      "batch this to the end of the session.\n" <>
      "This session is scoped deliberately: completing this phase alone is a\n" <>
      "successful outcome. Ignore any instruction to keep working until every task\n" <>
      "in tasks.md is complete — that condition does not apply to this session."
  end

  defp sweep_block(tasks) do
    ids = Enum.map_join(tasks, ", ", &(&1.id || &1.text))

    "\n\n---\n" <>
      "Complete ONLY these remaining unchecked tasks from tasks.md, in this order:\n" <>
      "#{ids}.\n" <>
      "Mark each task as [X] in tasks.md immediately as you complete it — do not\n" <>
      "batch this to the end of the session.\n" <>
      "Completing exactly these tasks is a successful outcome for this session."
  end

  # 032: versioned headless rule (contracts/prompt-and-tools.md §1), appended only
  # to the implement scopes and converge — every other prompt stays byte-identical.
  defp headless_rule(harness),
    do: "\n\n---\n" <> String.trim_trailing(Prompts.render("headless_rule", harness))

  # 063 — the fixed-environment note (contracts/session-prompt.md), unconditional, only
  # for the sessions that build and run the target: implement, converge and both
  # remediation builders. Every other prompt stays byte-identical.
  defp append_fixed_environment(prompt, phase)
       when phase in [:implement, :converge, :remediation],
       do: prompt <> "\n\n" <> String.trim_trailing(Prompts.load("fixed_environment"))

  defp append_fixed_environment(prompt, _phase), do: prompt

  # 070: a bug fix has no spec, so its `## NEEDS HUMAN` section lives beside the reports.
  defp append_bugfix_environment(prompt, feature, phase, attempt)
       when phase in @bugfix_run_phases do
    note =
      "fixed_environment_bugfix"
      |> Prompts.load()
      |> String.replace("{{NEEDS_HUMAN_FILE}}", BugDir.file(feature, attempt, :needs_human))

    prompt <> "\n\n" <> String.trim_trailing(note)
  end

  defp append_bugfix_environment(prompt, _feature, _phase, _attempt), do: prompt

  # 072: the marker and test-file fragments (re-fix on), the deferral fragment (verify after merge
  # on) and the re-fix evidence for a `fix` session that is itself a re-fix. A run with both
  # settings off, or a spec-driven feature, gets nothing — byte-identical to 071.
  defp append_bugfix_routing(prompt, feature, phase, attempt, opts)
       when phase in @bugfix_phases do
    max_refixes = Keyword.get(opts, :bugfix_max_refixes) || 0
    refix = Keyword.get(opts, :bugfix_refix) || 0
    accept_deferred? = Keyword.get(opts, :bugfix_accept_deferred) == true

    fragments =
      List.flatten([
        if(phase == :test and max_refixes > 0, do: ["bug_test_markers"], else: []),
        if(phase == :test and accept_deferred?, do: ["bug_test_deferred"], else: []),
        if(phase == :fix and max_refixes > 0, do: ["bug_fix_tests"], else: []),
        if(phase == :fix and refix > 0, do: ["bug_refix"], else: [])
      ])

    Enum.reduce(fragments, prompt, fn name, acc ->
      acc <> "\n\n" <> routing_fragment(name, feature, attempt, refix)
    end)
  end

  defp append_bugfix_routing(prompt, _feature, _phase, _attempt, _opts), do: prompt

  defp routing_fragment(name, feature, attempt, refix) do
    [{_, archived_fix}, {_, archived_test}] =
      BugDir.archive_names(feature, attempt, max(refix, 1))

    name
    |> Prompts.load()
    |> String.replace("{{REPORT_DIR}}", BugDir.path(feature, attempt))
    |> String.replace("{{REFIX}}", Integer.to_string(refix))
    |> String.replace("{{FIX_REPORT}}", archived_fix)
    |> String.replace("{{TEST_REPORT}}", archived_test)
    |> String.trim_trailing()
  end

  # 067 — same scope as the fixed-environment note. `engine_note?` is true only when the
  # container-engine note follows, so docker usage rules are stated once.
  defp append_capabilities(prompt, phase, capabilities, engine_note?)
       when phase in [:implement, :converge, :remediation | @bugfix_run_phases],
       do: prompt <> CapabilityNote.render(capabilities, engine_note?: engine_note?)

  defp append_capabilities(prompt, _phase, _capabilities, _engine_note?), do: prompt

  defp capabilities(opts),
    do: Keyword.get_lazy(opts, :capabilities, &Capability.declared/0)

  # 046 — same scope as the fixed-environment note: only the phases that build and run the target's
  # tests learn about the engine; every other prompt stays byte-identical.
  defp append_container_engine(prompt, phase, true)
       when phase in [:implement, :converge | @bugfix_run_phases],
       do: prompt <> ContainerEngine.prompt_note(true)

  defp append_container_engine(prompt, _phase, _container_engine), do: prompt

  # 047: every session is told about the operator's attachments (`""` when none).
  defp append_attachments(prompt, feature, phase, harness),
    do: prompt <> Autonomous.Attachments.prompt_block(feature, phase, harness)

  # 051: a feature started from a GitHub issue says so in every session (`""` when not).
  defp append_issue(prompt, feature, phase),
    do: prompt <> Autonomous.Issue.prompt_block(feature, phase)

  # Blank (nil/""/whitespace-only) guidance leaves the prompt byte-identical to
  # the no-opt build — only a non-blank string gets the trailing section.
  defp append_resume_prompt(prompt, resume_prompt) do
    if blank?(resume_prompt) do
      prompt
    else
      prompt <> "\n\n---\nOperator guidance (resume): " <> resume_prompt
    end
  end

  defp blank?(nil), do: true
  defp blank?(str) when is_binary(str), do: String.trim(str) == ""

  # 029: `InteractiveClarify.AnswerSet.render/2` already carries its own
  # leading "---" and full framing (contracts/needs-human-format.md), so this
  # only appends it — kept as its own function, separate from
  # `append_resume_prompt/2`, so both a resume note and an answer block can
  # appear together on a resumed feature's re-run.
  defp append_clarify_answers(prompt, answers) do
    if blank?(answers), do: prompt, else: prompt <> "\n\n" <> answers
  end

  # 032: only a backgrounding retry passes this, so every other prompt stays
  # byte-identical. Last block by design — it must be the final thing the model
  # reads. Commands are truncated so a pathological one cannot bloat the prompt.
  @background_retry_cmd_max 200

  defp append_background_retry(prompt, cmds) when cmds in [nil, []], do: prompt

  defp append_background_retry(prompt, cmds) when is_list(cmds) do
    items = Enum.map_join(cmds, "\n", &("- " <> String.slice(&1, 0, @background_retry_cmd_max)))

    prompt <>
      "\n\n---\nRetry note: the previous session for this step ended while waiting on a\n" <>
      "backgrounded command, so its result was never seen. Run each of these in the\n" <>
      "foreground, and do not end your turn until it returns. If you pass a `timeout`,\n" <>
      "keep it below the time left before the end time; if a command cannot finish before\n" <>
      "then, write this step's report or artifact first:\n" <> items
  end

  # 071 (FR-012): the session's own end time and budget, the very last block of every
  # prompt. The request is built just before `PhaseSession.run/3` starts the clock, so the
  # stated end time is never later than the real one. `ShellTimeouts` is untouched (FR-018).
  defp append_session_budget(prompt, opts) do
    ms = deadline_ms(opts)
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)

    end_utc =
      now
      |> DateTime.add(ms, :millisecond)
      |> Map.merge(%{second: 0, microsecond: {0, 0}})
      |> Calendar.strftime("%Y-%m-%d %H:%M UTC")

    minutes = if ms < 60_000, do: "<1", else: Integer.to_string(div(ms, 60_000))

    block =
      "session_budget"
      |> Prompts.load()
      |> String.replace("{{END_UTC}}", end_utc)
      |> String.replace("{{BUDGET_MIN}}", minutes)
      |> String.trim_trailing()

    prompt <> "\n\n" <> block
  end

  # Worktree-relative (resolves analyze finding I1): a phase runs with
  # `cwd = <worktree>`, so this is joined onto the worktree by the CLI, never
  # an absolute base-repo path. `nil` layout (tests, non-012 callers) falls
  # back to the pre-012 flat `Config.breakdown_dir/0`.
  @doc """
  The worktree-relative path the prompts name for `feature`'s seed file — for a bug fix,
  its bug report.
  """
  @spec report_ref(Feature.t(), Autonomous.Layout.t() | nil) :: String.t()
  def report_ref(feature, layout), do: breakdown_ref(feature, layout)

  defp breakdown_ref(%Feature{path: path}, nil) do
    Path.join(Config.breakdown_dir(), Path.basename(path))
  end

  defp breakdown_ref(%Feature{path: path}, layout) do
    Path.join(Layout.in_repo_rel(layout), Path.basename(path))
  end

  defp feature_tag(%Feature{id: id, slug: slug}), do: "Feature #{id} (#{slug})."
end
