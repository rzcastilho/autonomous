defmodule Autonomous.Actions.RunFeaturePhase do
  @moduledoc """
  Run one pipeline phase for the agent's feature and fold the result back into
  agent state. Routed by the `"phase.run"` signal (`data: %{phase: atom}`).

  Reads `feature`, `worktree`, `session_id`, and `ledger` from the agent state
  (`context[:agent].state`), builds the request with
  `PhaseRequest.build/3`, runs it through the harness, folds a `PhaseResult`,
  extracts the phase's **gate signals**, resolves and records cost, and writes
  `last_outcome` / `last_signals` / `session_id` / `history` / `cost_total` back
  to state. It does **not** decide the transition — the `FeatureRunner` owns
  `Pipeline.next/3`.

  Every gate that reads a file resolves **this feature's** spec directory
  through `SpecDir` first. A stacked worktree carries every earlier feature's
  `specs/` directory, so a `specs/**/…` glob answers a question about some other
  feature — see `SpecDir`'s docs for what that cost.

  Gate extraction:
  * `:clarify` → `needs_human?` when the transcript carries the literal
    `## NEEDS HUMAN` marker.
  * `:analyze` → `critical?` / `high?` from `AnalyzeResult.parse/1`; **malformed
    analyze JSON is an error outcome**, never a silent pass.
  * `:plan` / `:tasks` / `:implement` → `missing_artifact` when the phase
    returned a successful transcript but produced none of the files it exists to
    write. A phase can refuse, ask an unanswerable question, or no-op on a
    missing upstream artifact and still look perfectly successful — only the
    filesystem tells the truth.
  * `:converge` → `not_ready?` from the `## CONVERGE: NOT READY` marker.
  * `:assess` / `:review` / `:fix` / `:test` (070) → `bug`, the parsed report of this attempt;
    `missing_artifact` when it was not written, plus `unfilled_artifact?` when it is still the
    skeleton. `:assess` and `:review` also get `out_of_scope`, the paths they changed outside
    `.specify/bugs/`. Before any bugfix session the attempt's reports of this phase and of
    every later one are removed.
  """

  use Jido.Action,
    name: "run_feature_phase",
    description: "Run one Spec Kit phase and record the result into agent state",
    schema: [
      phase: [type: :atom, required: true],
      scope: [type: :any, required: false, default: nil],
      first_chunk: [type: :boolean, required: false, default: false],
      # Wall-clock deadline for this one session (ms), enforced by
      # `PhaseSession.reduce/2`; the caller sizes it (`Chunking.deadline_ms/2`
      # for a chunk, the phase timeout otherwise). `nil` = `Config.phase_timeout/0`.
      deadline_ms: [type: {:or, [nil, :pos_integer]}, required: false, default: nil],
      # 029: the rendered "Operator answers" block for a clarify re-run after
      # an interactive-clarify round is answered. Folded into the prompt only
      # at `phase == :clarify` (below) — `nil` everywhere else, byte-identical
      # to today (FR-002).
      operator_answers: [type: {:or, [nil, :string]}, required: false, default: nil],
      # 032: commands the previous attempt left backgrounded; folded into the
      # prompt as a corrective note. `nil` everywhere but a backgrounding retry.
      background_retry: [type: :any, required: false, default: nil],
      # 040: identity facets of this session for its conversation capture.
      conversation: [type: :any, required: false, default: nil],
      # 070: the attempt a bugfix phase belongs to (`nil` = not a bugfix phase / attempt 1).
      bugfix_attempt: [type: {:or, [nil, :pos_integer]}, required: false, default: nil],
      # 072: the re-fix this bugfix session belongs to (0 = none) and the run's two routing
      # settings, which only decide which prompt fragments a bugfix session gets.
      bugfix_refix: [type: :non_neg_integer, required: false, default: 0],
      bugfix_max_refixes: [type: :non_neg_integer, required: false, default: 0],
      bugfix_accept_deferred: [type: :boolean, required: false, default: false]
    ]

  require Logger

  alias Autonomous.{
    AnalyzeResult,
    ArtifactSubstance,
    BranchGuard,
    BugDir,
    BugReport,
    Capability,
    Config,
    ConversationSite,
    Cost,
    Ledger,
    HarnessRoute,
    NeedsHuman,
    PhaseRequest,
    PhaseResult,
    PhaseSession,
    SpecDir,
    WorkspaceTrust,
    Worktree
  }

  # Converge's verdict line (see priv/prompts/converge.md). Line-anchored for the
  # same reason as the NEEDS HUMAN marker: prose that *mentions* the marker must
  # not trip the gate. Absence of any marker is treated as ready — the artifact
  # gate is the primary net for an unbuilt feature, so a model that forgets the
  # line does not fail an otherwise good run.
  @converge_not_ready_marker ~r/^\#\#[ \t]+CONVERGE:[ \t]+NOT READY[ \t]*$/m

  @bugfix_phases Autonomous.Pipeline.phases(:bugfix)
  # Suffix appended to an artifact name when the file exists but is untouched scaffolding.
  # Matched, not reconstructed, so the producers stay in sync.
  @unfilled " (unfilled template)"
  # Assess and review may only write reports (FR-009a).
  @read_only_bugfix_phases [:assess, :review]

  @impl true
  def run(%{phase: phase} = params, context) do
    state = context[:agent].state
    scope = Map.get(params, :scope)

    # Probed before the harness request is issued — the only moment "absent
    # at start" is observable (net two, research R5). Independent of the
    # artifact gate by construction: different map, different moment.
    artifact_absent? = artifact_absent_at_start?(phase, state)

    # Each Spec Kit phase is a fresh `claude -p` session — phase state persists in
    # repo files, not the session. We capture the session id into agent state for
    # observability/cancellation, but never resume it into the next phase's
    # request (that would hit the adapter's resume path). Mid-pipeline session
    # resume is a v2 concern.
    deadline_ms = Map.get(params, :deadline_ms) || Config.phase_timeout()

    collector = WorkspaceTrust.Collector.start()
    attempt = Map.get(params, :bugfix_attempt) || 1
    # 070: clear first (R6a), then snapshot, so the removal is not read as the session's edit.
    clear_reports(phase, state, attempt)
    before = scope_snapshot(phase, state.worktree)

    request =
      PhaseRequest.build(state.feature, phase,
        cwd: worktree_path(state.worktree),
        resume_prompt: resume_prompt_for(state, phase, params),
        layout: state.layout,
        scope: scope,
        clarify_answers: if(phase == :clarify, do: Map.get(params, :operator_answers)),
        background_retry: Map.get(params, :background_retry),
        deadline_ms: deadline_ms,
        harness: HarnessRoute.resolve(phase, Map.get(state, :run_context)),
        bugfix_attempt: attempt,
        bugfix_refix: Map.get(params, :bugfix_refix, 0),
        bugfix_max_refixes: Map.get(params, :bugfix_max_refixes, 0),
        bugfix_accept_deferred: Map.get(params, :bugfix_accept_deferred, false),
        evidence: evidence(phase, state, attempt)
      )

    {capture, request} =
      ConversationSite.open(
        ConversationSite.identity(state, phase, conversation_opts(params)),
        request
      )

    {result, refs} =
      ConversationSite.reduce(capture, fn ->
        PhaseSession.run(request, deadline_ms, ConversationSite.session_opts(capture, collector))
      end)

    result = WorkspaceTrust.settle(result, collector)

    {outcome, signals} = classify(phase, result, Map.put(state, :bugfix_attempt, attempt), scope)

    signals =
      signals
      |> put_out_of_scope(before, state.worktree)
      |> put_artifact_absent_at_start(artifact_absent?)
      |> PhaseResult.reset_background(Map.get(state, :last_signals))
      |> PhaseResult.reset_session_died(Map.get(state, :last_signals))
      |> PhaseResult.put_deadline(result)
      |> PhaseResult.reset_deadline(Map.get(state, :last_signals))

    {amount, kind} = Cost.for_phase(phase, result)
    record_cost(state.ledger, amount, kind)

    {:ok,
     %{
       phase: phase,
       last_result: result,
       last_outcome: outcome,
       last_signals: signals,
       session_id: result.session_id || state.session_id,
       conversations: refs,
       cost_total: (state.cost_total || 0.0) + amount,
       history: [entry(phase, outcome, amount, kind, result) | state.history]
     }}
  end

  # ---- bugfix phases (070) -------------------------------------------------

  defp clear_reports(phase, state, attempt) when phase in @bugfix_phases do
    root = worktree_path(state.worktree)

    state.feature
    |> BugDir.clear_from(attempt, phase)
    |> Enum.each(&File.rm(Path.join(root, &1)))
  end

  defp clear_reports(_phase, _state, _attempt), do: :ok

  defp evidence(:assess, state, attempt) do
    root = worktree_path(state.worktree)

    state.feature
    |> BugDir.evidence(attempt)
    |> Enum.filter(&File.exists?(Path.join(root, &1)))
  end

  defp evidence(_phase, _state, _attempt), do: []

  defp scope_snapshot(phase, %Worktree{} = worktree) when phase in @read_only_bugfix_phases,
    do: Worktree.snapshot(worktree)

  defp scope_snapshot(_phase, _worktree), do: nil

  defp put_out_of_scope(signals, nil, _worktree), do: signals

  # Fails closed: a tree that cannot be read is not proven unchanged (Principle II).
  defp put_out_of_scope(signals, before, worktree) do
    paths =
      with {:ok, before} <- before,
           {:ok, changed} <- Worktree.changed_since(worktree, before) do
        Enum.reject(changed, &String.starts_with?(&1, BugDir.keep_prefix()))
      else
        {:error, detail} -> ["(worktree unreadable: #{detail})"]
      end

    Map.put(signals, :out_of_scope, paths)
  end

  defp conversation_opts(params) do
    case Map.get(params, :conversation) do
      opts when is_list(opts) -> opts
      _ -> []
    end
  end

  # Operator guidance is scoped to exactly the phase the run was resumed at — and, for a bug fix
  # (072, FR-022), to the attempt it was resumed in, plus that phase's re-fix `fix` when resumed
  # at `test` —
  # the fixed `resume_phase` anchor, not the currently-advancing `phase` — and,
  # unchanged, reinjects on every retry of that phase (run_feature_phase_test.exs
  # "resume_prompt re-injects on every retry"). A *chunked* implement step
  # dispatches many `"phase.run"` signals that all carry `phase: :implement`,
  # so that same match would otherwise repeat the note into every task-phase's
  # session — `ChunkRunner` marks exactly one dispatch `first_chunk: true`
  # (contracts/checkpoint-implement-chunk.md §4, FR-024) and every other
  # scoped (`scope != nil`) call gets none, matching "guidance reaches the
  # first dispatched task-phase session, matching existing whole-step resume
  # behaviour" without touching the non-chunked path's retry semantics at all.
  #
  # The one exception is the sweep: it is the session that owns whatever the
  # task-phases left unchecked, and an operator resuming a feature that
  # failed `{:unchecked_tasks, _}` is almost always talking about exactly
  # those tasks. Without this the guidance lands on a task-phase that is
  # already complete and the sweep — the only session that could act on it —
  # never sees a word of it (observed live: 002/T105, mod-player).
  defp resume_prompt_for(state, phase, params) when phase in @bugfix_phases do
    attempt = Map.get(params, :bugfix_attempt) || 1
    refix = Map.get(params, :bugfix_refix, 0)

    cond do
      # A new attempt starts from a reverted tree; the guidance was about the one resumed.
      attempt != (Map.get(state, :resume_attempt) || 1) -> nil
      phase == state.resume_phase -> state.resume_prompt
      # Resumed at `test`: the re-fix `fix` the test report sends back to is that phase's loop.
      state.resume_phase == :test and phase == :fix and refix > 0 -> state.resume_prompt
      true -> nil
    end
  end

  defp resume_prompt_for(state, phase, params) do
    cond do
      phase != state.resume_phase -> nil
      is_nil(Map.get(params, :scope)) -> state.resume_prompt
      Map.get(params, :first_chunk, false) -> state.resume_prompt
      match?({:sweep, _}, Map.get(params, :scope)) -> state.resume_prompt
      true -> nil
    end
  end

  # ---- gate classification ------------------------------------------------

  # Branch-drift gate (027, US2) — ahead of every other clause, including the
  # incomplete-session gate. A session that ends off the orchestrator's branch
  # is never trusted for its own gate signals: whatever it wrote landed
  # somewhere else, so nothing past this point should be classified as if the
  # phase actually ran on the branch the orchestrator expects.
  defp classify(phase, result, state, scope) do
    case branch_drift(state.worktree) do
      nil -> classify_after_drift(phase, result, state, scope)
      drift -> {:error, %{branch_drift: drift}}
    end
  end

  # `Worktree.current_branch/1` fails closed (an unreadable HEAD counts as
  # drift, `observed: {:detached, "unknown"}`) — Principle II. A `nil`
  # worktree (dry run / unit test) skips the check entirely.
  defp branch_drift(%Worktree{branch: expected} = worktree) do
    case Worktree.current_branch(worktree) do
      {:ok, observed} ->
        case BranchGuard.check(expected, observed) do
          :ok -> nil
          {:drift, d} -> d
        end

      {:error, _reason} ->
        %{expected: expected, observed: {:detached, "unknown"}}
    end
  end

  defp branch_drift(_worktree), do: nil

  # Incomplete-session gate, ahead of every phase-specific clause.
  #
  # A headless session that ends its turn ends the session — there is no next
  # turn in which a background subagent's result could arrive, and nothing
  # collects it afterwards. So a `:session_completed` carrying unreturned tool
  # calls is a session that stopped mid-flight while reporting success, and
  # `PhaseResult.outstanding_work?/1` is the mechanical signature of it.
  #
  # Suppressed when the phase's own artifact gate is satisfied: the contract of
  # an artifact-producing phase is the file, and a filled-in file is positive
  # evidence the contract was met no matter what the model left dangling. That
  # keeps the detector from second-guessing a phase that demonstrably worked,
  # and leaves it as the generic net for the phases that have no artifact gate
  # at all (`:specify`, `:clarify`, `:analyze`, `:converge`, `:describe`).
  #
  # Background-wait gate (032, US1) sits ahead of it: a command the CLI moved to
  # the background and the model never went back for is the same "ended its turn
  # mid-flight" failure, but one `outstanding_work?/1` cannot see — the backgrounding
  # *result* returned, so every call id is matched. It is suppressed only for
  # `:plan`/`:tasks` whose artifact gate is satisfied (same rationale as below);
  # never for `:implement`, where the artifact gate says nothing about whether the
  # verification the model backgrounded ever ran.
  # Session-death gate (034): the harness session died instead of finishing —
  # checked after branch drift (027 keeps its "first" invariant), ahead of
  # every other gate. The signal carries `%{kind:, excerpt:}`.
  defp classify_after_drift(
         _phase,
         %PhaseResult{error: {:session_died, _, _}} = r,
         _state,
         _scope
       ) do
    {:error, %{session_died: PhaseResult.session_died(r)}}
  end

  # Missing-dependency gate (063, FR-010) — after drift and session death, ahead
  # of the background-wait and incomplete-session gates. An unresolved
  # `## NEEDS HUMAN` section in this feature's `spec.md` after an implement or
  # converge session means the session could not proceed in the fixed
  # environment; the session's own outcome is passed through untouched.
  defp classify_after_drift(phase, %PhaseResult{} = r, state, scope)
       when phase in [:implement, :converge] do
    case NeedsHuman.Scan.classify(state.worktree, state.feature, Capability.declared()) do
      nil -> classify_after_scan(phase, r, state, scope)
      signals -> {outcome_of(r), signals}
    end
  end

  # 070 (research R6): a bug fix has no spec; the section lives beside the attempt's reports.
  defp classify_after_drift(phase, %PhaseResult{} = r, state, scope)
       when phase in [:assess, :fix, :test] do
    file = BugDir.file(state.feature, state.bugfix_attempt, :needs_human)

    case NeedsHuman.Scan.classify(state.worktree, file, Capability.declared()) do
      nil -> classify_after_scan(phase, r, state, scope)
      signals -> {outcome_of(r), signals}
    end
  end

  defp classify_after_drift(phase, %PhaseResult{} = r, state, scope),
    do: classify_after_scan(phase, r, state, scope)

  defp classify_after_scan(phase, %PhaseResult{status: :ok} = r, state, scope) do
    case PhaseResult.stranded_background(r) do
      [_ | _] = cmds ->
        if phase in [:plan, :tasks] and gate_satisfied?(phase, state, scope) do
          classify_incomplete(phase, r, state, scope)
        else
          Logger.warning(
            "phase #{phase} ended waiting on backgrounded command(s): " <>
              "#{Enum.join(cmds, "; ")} — treating as incomplete"
          )

          {:error, %{outstanding_work?: true, backgrounded: cmds}}
        end

      [] ->
        classify_incomplete(phase, r, state, scope)
    end
  end

  defp classify_after_scan(phase, %PhaseResult{} = r, state, scope),
    do: classify_gate(phase, r, state, scope)

  defp classify_incomplete(phase, %PhaseResult{} = r, state, scope) do
    if PhaseResult.outstanding_work?(r) and not gate_satisfied?(phase, state, scope) do
      Logger.warning(
        "phase #{phase} reported success with unreturned tool calls " <>
          "(#{Enum.join(PhaseResult.outstanding_calls(r), ", ")}) — treating as incomplete"
      )

      {:error, %{outstanding_work?: true}}
    else
      classify_gate(phase, r, state, scope)
    end
  end

  # True when `phase` has an artifact gate and it passes. A scoped implement
  # chunk counts as satisfied — its gate is deferred to `ChunkRunner`'s roll-up
  # and this detector must never pre-empt that.
  defp gate_satisfied?(:implement, _state, scope) when not is_nil(scope), do: true

  defp gate_satisfied?(phase, state, _scope) when phase in [:plan, :tasks, :implement],
    do: is_nil(missing_artifact(state.worktree, phase, feature: state.feature))

  defp gate_satisfied?(_phase, _state, _scope), do: false

  # Escalate if the marker is in the clarify RESPONSE **or** left unresolved in
  # the spec file. The reviewer can write `## NEEDS HUMAN` into `spec.md` while
  # its response summary reads clean — checking only the response lets a real,
  # material escalation slip past the gate, and the next phase (`plan`) then
  # refuses on the unresolved clarification but reports `:ok` (a false-green).
  defp classify_gate(:clarify, %PhaseResult{} = r, state, _scope) do
    needs_human? =
      NeedsHuman.present?(r.final_text) or
        spec_has_needs_human?(state.worktree, state.feature)

    {outcome_of(r), %{needs_human?: needs_human?}}
  end

  defp classify_gate(:analyze, %PhaseResult{status: :ok} = r, _state, _scope) do
    case AnalyzeResult.parse(r.final_text) do
      {:ok, parsed} -> {:ok, %{critical?: parsed.critical?, high?: parsed.high?}}
      # malformed / absent analyze JSON = failure, not a silent pass
      {:error, _reason} -> {:error, %{critical?: false}}
    end
  end

  # A chunked (scoped) implement session defers the artifact gate to
  # `ChunkRunner`, which evaluates it once on the roll-up (research R10) — a
  # single task-phase's scoped session legitimately writes nothing (e.g. a
  # doc-only phase) without that meaning the feature produced no
  # implementation at all.
  defp classify_gate(:implement, %PhaseResult{status: :ok}, _state, scope)
       when not is_nil(scope) do
    {:ok, %{}}
  end

  # Artifact gate: a successful transcript proves nothing — check the tree.
  defp classify_gate(phase, %PhaseResult{status: :ok}, state, _scope)
       when phase in [:plan, :tasks, :implement] do
    case missing_artifact(state.worktree, phase, feature: state.feature) do
      nil ->
        {:ok, %{}}

      artifact ->
        # `unfilled_artifact?` splits the two ways this gate fails, because they
        # deserve different retry treatment (see `PhaseStep`): a file that was
        # never written usually means a deterministic refusal, while a file left
        # as scaffolding is positive evidence the model started and stopped.
        # Added only in the unfilled case, so the signal map for a plainly
        # missing artifact stays byte-identical to what it has always been.
        signals = %{missing_artifact: artifact}

        {:ok,
         if(unfilled?(artifact), do: Map.put(signals, :unfilled_artifact?, true), else: signals)}
    end
  end

  defp classify_gate(:converge, %PhaseResult{status: :ok} = r, _state, _scope) do
    {:ok, %{not_ready?: Regex.match?(@converge_not_ready_marker, r.final_text || "")}}
  end

  # 070: the report is the artifact and its fields are the signals.
  defp classify_gate(phase, %PhaseResult{status: :ok}, state, _scope)
       when phase in @bugfix_phases do
    file = BugDir.file(state.feature, state.bugfix_attempt, BugDir.report_kind(phase))

    case File.read(Path.join(worktree_path(state.worktree), file)) do
      {:ok, content} -> {:ok, report_signals(phase, file, content)}
      {:error, _reason} -> {:ok, %{missing_artifact: file}}
    end
  end

  defp classify_gate(_phase, %PhaseResult{} = r, _state, _scope), do: {outcome_of(r), %{}}

  defp report_signals(phase, file, content) do
    case parse_report(phase, content) do
      {:ok, bug} -> %{bug: bug}
      :unfilled -> %{missing_artifact: file <> @unfilled, unfilled_artifact?: true}
    end
  end

  defp parse_report(:assess, content), do: BugReport.parse_assessment(content)
  defp parse_report(:review, content), do: BugReport.parse_review(content)
  defp parse_report(:fix, content), do: BugReport.parse_fix(content)
  defp parse_report(:test, content), do: BugReport.parse_test(content)

  # ---- empty-checkpoint net (net two) --------------------------------------

  # Deliberately not `@phase_artifacts` — `:specify` is armed for the
  # empty-checkpoint net only and gains no artifact gate of its own
  # (research R6; contracts/empty-checkpoint.md §2).
  @checkpoint_artifacts %{specify: "spec.md", plan: "plan.md", tasks: "tasks.md"}

  # `nil` when unarmed or when there is no worktree — the signal is then
  # simply not emitted, and `Checkpoint.verdict/3` reads a missing key as
  # `false`, matching today's behaviour byte-for-byte.
  defp artifact_absent_at_start?(phase, state) do
    case {Map.get(@checkpoint_artifacts, phase), state.worktree} do
      {nil, _} -> nil
      {_leaf, nil} -> nil
      {leaf, %{path: path}} -> is_nil(SpecDir.file(path, state.feature, leaf))
    end
  end

  defp put_artifact_absent_at_start(signals, nil), do: signals

  defp put_artifact_absent_at_start(signals, absent?),
    do: Map.put(signals, :artifact_absent_at_start?, absent?)

  # ---- artifact gate ------------------------------------------------------

  # Resolved through `SpecDir`, not globbed. `specs/**/plan.md` asks "does a
  # plan.md exist anywhere in this tree", and in a stacked worktree — which
  # carries every earlier feature's `specs/` directory — the answer is yes before
  # this feature's plan phase has written a thing. The gate exists to prove
  # *this* feature produced the file, so a prior feature's copy satisfying it is
  # a false green: plan reports :ok, and the failure only surfaces later as
  # something less obvious. `SpecDir` still tolerates a differently-named spec
  # dir, which is what the glob was really buying.
  @phase_artifacts %{plan: "plan.md", tasks: "tasks.md"}

  # Paths that exist even when nothing was implemented — spec/plan/task docs, the
  # single-spec seed, and the orchestrator's own logs.
  @non_implementation_prefixes ~w(specs/ docs/breakdown/ .speckit_logs/ .speckit-transcripts/ .specify/)

  @doc """
  Whether an `:implement` worktree carries no implementation changes
  (research R10) — `"implementation changes"` when there's nothing to show,
  else `nil`. Exposed for `ChunkRunner`, which runs this same check once on
  the roll-up when the per-chunk gate was deferred (`classify/4` above, scope
  present).

  `:since` (a git ref) additionally counts changes already **committed** after
  that point — `ChunkRunner` commits at every task-phase boundary (FR-023a),
  so by roll-up time a chunked run's changes are no longer sitting dirty in
  the tree; without `:since` the plain dirty-tree check below would see
  nothing and wrongly report a successful implementation as missing one.

  The ref must be the branch's **fork point from its stack base**
  (`Worktree.fork_point/2`), not the worktree's HEAD when the invocation
  started. HEAD only agrees with the fork point on a feature's *first*
  implement invocation; on a resume, every earlier task phase's commit is
  already below it, and the gate then judges the feature on the resumed slice
  alone — failing a fully-implemented feature whose resumed slice happened to
  write no code. Non-chunked callers omit it and get dirty-tree-only behavior.
  """
  @spec missing_implement_artifact(Autonomous.Worktree.t() | nil, keyword()) ::
          String.t() | nil
  def missing_implement_artifact(worktree, opts \\ []),
    do: missing_artifact(worktree, :implement, opts)

  # No worktree (dry runs / unit tests) → nothing to check.
  defp missing_artifact(%{path: path}, phase, opts) when is_binary(path) do
    case phase do
      :implement ->
        if implementation_changes?(path, Keyword.get(opts, :since)),
          do: nil,
          else: "implementation changes"

      _ ->
        scoped_artifact(path, @phase_artifacts[phase], Keyword.get(opts, :feature), phase)
    end
  end

  defp missing_artifact(_worktree, _phase, _opts), do: nil

  # An unresolvable spec dir reports the artifact missing — the opposite
  # direction from the clarify scan, and deliberately so: this gate exists to
  # fail loud when a phase produced nothing, and "I could not find where this
  # feature's files live" is not evidence that it produced them.
  #
  # Existence is necessary but not sufficient. `setup-plan.sh` copies
  # `plan-template.md` into place *before* the model writes anything, so a plan
  # session that ends early leaves a file that satisfies a pure existence check
  # while containing no plan at all — `ArtifactSubstance` is what tells the two
  # apart. The reason string stays short and stable because the console and the
  # run report render it verbatim; the matched families go to the log.
  defp unfilled?(artifact) when is_binary(artifact), do: String.ends_with?(artifact, @unfilled)
  defp unfilled?(_artifact), do: false

  defp scoped_artifact(worktree_path, leaf, feature, phase) do
    case SpecDir.file(worktree_path, feature, leaf) do
      nil ->
        leaf

      found ->
        case ArtifactSubstance.verdict(found, phase, worktree: worktree_path) do
          :filled ->
            nil

          {:unfilled, families} ->
            Logger.warning(
              "#{phase} left #{leaf} as unfilled scaffolding " <>
                "(#{Enum.map_join(families, ", ", &to_string/1)})"
            )

            leaf <> @unfilled
        end
    end
  end

  # True when the worktree carries at least one change outside the spec/doc
  # scaffolding — i.e. implement actually wrote code. A git failure returns true
  # (can't tell → don't fail the feature on a broken probe). `since` (a git
  # ref) additionally counts changes already committed after that point — see
  # `missing_implement_artifact/2`.
  defp implementation_changes?(worktree_path, since) do
    case changed_paths(worktree_path, since) do
      {:ok, paths} -> Enum.any?(paths, &implementation_path?/1)
      :error -> true
    end
  end

  defp changed_paths(worktree_path, nil) do
    case System.cmd("git", ["-C", worktree_path, "status", "--porcelain"], stderr_to_stdout: true) do
      {out, 0} -> {:ok, out |> String.split("\n", trim: true) |> Enum.map(&changed_path/1)}
      _ -> :error
    end
  end

  defp changed_paths(worktree_path, since) do
    with {:ok, dirty} <- changed_paths(worktree_path, nil),
         {committed, 0} <-
           System.cmd("git", ["-C", worktree_path, "diff", "--name-only", since, "HEAD"],
             stderr_to_stdout: true
           ) do
      {:ok, dirty ++ String.split(committed, "\n", trim: true)}
    else
      _ -> :error
    end
  end

  # Porcelain v1 line: 2 status chars + space + path (renames use "old -> new").
  defp changed_path(line) do
    line |> String.slice(3..-1//1) |> String.split(" -> ") |> List.last() |> String.trim("\"")
  end

  defp implementation_path?(""), do: false

  defp implementation_path?(path),
    do: not Enum.any?(@non_implementation_prefixes, &String.starts_with?(path, &1))

  # True when **this feature's** `spec.md` still carries an unresolved
  # `## NEEDS HUMAN` heading (line-anchored, same as the response check).
  #
  # Scoped, not globbed: a stacked worktree carries every earlier feature's
  # `specs/` directory, so scanning `specs/**/spec.md` escalated a clean feature
  # because some *previous* feature's spec still held a marker — and once one
  # feature legitimately escalates, its marker stays in the tree and every
  # descendant inherits the escalation.
  #
  # An unresolvable spec dir reads as "no marker": this file scan is the
  # secondary net behind the clarify response check, and escalating on a file we
  # cannot even identify as this feature's would block good runs. No worktree
  # (dry runs / tests) → false, unchanged.
  defp spec_has_needs_human?(worktree, feature),
    do: NeedsHuman.Scan.missing_dependencies(worktree, feature) != nil

  # A run that did not reach a successful terminal event is an error outcome
  # (covers :error and :incomplete).
  defp outcome_of(%PhaseResult{status: :ok}), do: :ok
  defp outcome_of(%PhaseResult{}), do: :error

  # ---- helpers ------------------------------------------------------------

  # A session death (034) also records its error, so every dead attempt —
  # including one that is then retried — stays visible in the history.
  defp entry(phase, outcome, amount, kind, %PhaseResult{} = result) do
    base = %{phase: phase, outcome: outcome, cost: amount, cost_kind: kind}

    case result.error do
      {:session_died, _, _} = error -> Map.put(base, :error, error)
      _ -> base
    end
  end

  defp worktree_path(%{path: path}), do: path
  defp worktree_path(_), do: Autonomous.Config.repo()

  defp record_cost(nil, _amount, _kind), do: :ok
  defp record_cost(ledger, amount, kind), do: Ledger.record(ledger, nil, amount, kind)
end
