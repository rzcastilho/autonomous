defmodule Autonomous.Web.EscalationsLive do
  @moduledoc """
  US3 — Escalations (`/escalations`): lists every diverted (`:escalated`,
  `:halted`, `:failed`) feature with its checkpoint pointer, clarify
  questions, and recorded run context, and drives recovery — a guided
  `resume/2` (with operator guidance + start-phase override) or a full
  restart via `resolve/2` + `run/1` (`specs/008-control-plane/tasks.md`
  T046-T053).

  Reads the same `ConsoleReadModel.merge/3` view as Mission Control (one
  status→color palette, one phase order — FR-034) and filters it to diverted
  features; `Autonomous.run_detail/1`'s per-feature `checkpoint`
  (018) supplies the pointer and, for `:escalated` features, the feature's
  worktree is globbed for its `spec.md`'s `## NEEDS HUMAN` block (FR-021). No
  checkpoint steers the view to full-restart only — `resume/2` is never
  offered without one (FR-023). The run it reads that detail from is resolved
  parked-first (019), since the escalation that brought the operator here is
  usually the same one that parked the run — and so are both recovery actions:
  with a parked run, resume routes through `continue_run/1` and full restart
  decides `:end` for `resolve/1`, because neither `resume/2` nor `run/1` can
  see (or supersede) a parked run on its own.

  Test seam: `Application.get_env(:autonomous, :console_test_runner)`,
  mirroring `TriggerLive`, is injected as the `:runner` opt on both recovery
  actions so LiveView tests never touch a real worktree/CLI.
  """

  use Autonomous.Web, :live_view

  # Bounded wait on the run controller (feature 038); past it the action reports
  # "unreachable" instead of crashing the view.
  @run_wait_ms 5_000

  alias Autonomous.{
    BugfixOutcome,
    DeadlineOutcome,
    Config,
    ConsoleProjection,
    ConsoleReadModel,
    Feature,
    NeedsHuman,
    Report,
    Pipeline,
    RepoIdentity,
    SpecDir,
    TaskPhaseRef,
    TaskPlan,
    Worktree
  }

  alias Autonomous.TaskPlan.TaskPhase
  alias Autonomous.Web.DeclaredCapabilityView

  @diverted_statuses [:escalated, :halted, :failed]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(Autonomous.PubSub, ConsoleProjection.topic())
    end

    {:ok,
     socket
     |> assign(
       page_title: "Escalations",
       current_path: "/escalations",
       selected_feature_id: nil,
       remediation_models: Config.valid_models(),
       answer_error: nil,
       answer_defaults: %{}
     )
     |> refresh()}
  end

  # Diverted features are rare state-changing events (not a hot render loop
  # like Mission Control's feed), so every broadcast just recomputes the list
  # from the authoritative sources rather than patching in place.
  @impl true
  def handle_info({:console, _kind, _payload}, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket) do
    view =
      ConsoleReadModel.merge(coordinator_status(), ConsoleProjection.read_safe())

    run_id = current_run_id()

    assign(socket,
      run_id: run_id,
      escalations: build_escalations(view, current_run_detail(run_id)),
      awaiting: Autonomous.pending_questions()
    )
  end

  # 019 (contracts/parked-run.md § 6), mirroring `MissionControlLive`: an
  # escalation that leaves nothing in flight *parks* its run, and
  # `current_run_id/0` only ever finds an `:in_flight` one. Without the parked
  # lookup first, the very run this page exists to recover from resolves to
  # `nil`, every feature's checkpoint reads as absent, and the guided
  # `resume/2` form is withheld exactly when it is needed (FR-023).
  defp current_run_id do
    repo_id = RepoIdentity.partition(Config.repo())

    case Autonomous.Store.parked_run(repo_id) do
      {:ok, %{run_id: run_id}} -> run_id
      _ -> Autonomous.current_run_id()
    end
  end

  defp current_run_detail(nil), do: nil

  defp current_run_detail(run_id) do
    case Autonomous.run_detail(run_id) do
      {:ok, detail} -> detail
      _ -> nil
    end
  end

  defp coordinator_status, do: ConsoleProjection.coordinator_or_last_known()

  # ---- EscalationView assembly (data-model.md) -----------------------------

  defp build_escalations(view, run_detail) do
    run_context = run_detail && run_detail.settings

    view.per_feature
    |> Enum.filter(fn {_id, f} -> f.status in @diverted_statuses end)
    |> Enum.sort_by(fn {id, _f} -> id end)
    |> Enum.map(fn {id, feature} ->
      escalation_view(id, feature, feature_detail(run_detail, id), run_context)
    end)
  end

  defp feature_detail(nil, _id), do: nil

  defp feature_detail(%{features: features}, id),
    do: Enum.find(features, &(&1.feature_id == id))

  defp escalation_view(id, feature, feature_detail, run_context) do
    checkpoint = feature_detail && feature_detail.checkpoint
    identity = identity(id, feature, feature_detail)
    default_phase = default_phase(checkpoint, identity.workflow)

    %{
      id: id,
      feature: feature,
      checkpoint: checkpoint,
      run_context: run_context,
      divert_reason: divert_reason(checkpoint),
      clarify: clarify_block(identity, feature.status),
      identity: identity,
      default_phase: default_phase,
      task_phase_picker: task_phase_picker(identity, checkpoint, default_phase)
    }
  end

  # ---- task-phase picker (US2, checkpoint-implement-chunk.md §4) ----------

  # Meaningful only for an implement resume over a structured task list —
  # every other diverted feature (or an unstructured/no-`tasks.md` target)
  # gets no picker at all, so `resume/2` behaves exactly as it did before this
  # feature (FR-019 spirit, SC-005).
  defp task_phase_picker(_identity, _checkpoint, phase) when phase != :implement, do: nil

  defp task_phase_picker(identity, checkpoint, :implement) do
    plan = identity |> Worktree.locate() |> Map.fetch!(:path) |> TaskPlan.load(identity)

    if plan.structured? do
      ref = ref_from_checkpoint(checkpoint)
      {:ok, tp, match_kind} = TaskPlan.locate(plan, ref)

      %{
        task_phases: plan.task_phases,
        total: TaskPlan.task_phase_count(plan),
        default_ordinal: tp.ordinal,
        weak_match?: match_kind != :number
      }
    end
  end

  defp ref_from_checkpoint(%{implement_chunk: %{} = chunk}) do
    %TaskPhaseRef{
      ordinal: Map.get(chunk, :ordinal),
      number: Map.get(chunk, :number),
      title: Map.get(chunk, :title)
    }
  end

  defp ref_from_checkpoint(_checkpoint), do: nil

  # The store's `feature_run` record wins when present (018) — it carries the
  # exact slug/path the feature ran under; otherwise Coordinator's own
  # `Feature` struct still knows the slug (it is tracking this feature this
  # run) — `path` degrades to `""`, harmless: nothing downstream reads it
  # except a future checkpoint write.
  defp identity(id, _feature, %{slug: slug} = feature_detail) when is_binary(slug) do
    %Feature{
      id: id,
      number: identity_number(id, feature_detail),
      slug: slug,
      path: feature_detail.path || "",
      group: Map.get(feature_detail, :group, :backlog),
      created_at: Map.get(feature_detail, :created_at),
      spec_number: Map.get(feature_detail, :spec_number),
      workflow: Map.get(feature_detail, :workflow) || :sdd
    }
  end

  defp identity(id, feature, _feature_detail) do
    %Feature{
      id: id,
      number: identity_number(id, %{}),
      slug: feature.slug,
      path: "",
      workflow: Map.get(feature, :workflow) || :sdd
    }
  end

  defp identity_number(id, source) do
    Map.get(source, :number) || String.to_integer(id)
  end

  defp divert_reason(%{reason: reason}), do: reason
  defp divert_reason(_checkpoint), do: nil

  defp default_phase(%{phase: phase}, _workflow) when not is_nil(phase), do: phase
  defp default_phase(_checkpoint, workflow), do: Pipeline.first(workflow)

  # Clarify questions only apply to the clarify-gate divert (`:escalated`);
  # `:halted`/`:failed` features have no `## NEEDS HUMAN` block to surface.
  defp clarify_block(_identity, status) when status != :escalated, do: nil

  # This feature's own spec.md, resolved through `SpecDir` rather than globbed:
  # a stacked worktree carries every earlier feature's `specs/` directory, so the
  # glob surfaced whichever escalation sorted first — reliably an *older*
  # feature's question, presented to the operator as this one's.
  defp clarify_block(identity, :escalated) do
    identity
    |> Worktree.locate()
    |> Map.fetch!(:path)
    |> SpecDir.file(identity, "spec.md")
    |> extract_needs_human()
  end

  defp extract_needs_human(nil), do: nil

  defp extract_needs_human(file) do
    case File.read(file) do
      {:ok, content} -> NeedsHuman.extract(content)
      _ -> nil
    end
  end

  # ---- recovery actions (FR-022, FR-023) -----------------------------------

  @impl true
  def handle_event(
        "resume",
        %{"feature_id" => id, "prompt" => prompt, "from" => from} = params,
        socket
      ) do
    case Enum.find(socket.assigns.escalations, &(&1.id == id)) do
      nil ->
        {:noreply, socket}

      escalation ->
        opts =
          test_opts()
          |> Keyword.put(:features, [escalation.identity])
          |> Keyword.put(:prompt, blank_to_nil(prompt))
          |> Keyword.put(:from, safe_phase!(from, escalation))
          |> Keyword.put(:remediation_prompt, blank_to_nil(Map.get(params, "remediation_prompt")))
          |> Keyword.put(:remediation_model, blank_to_nil(Map.get(params, "remediation_model")))
          |> maybe_put_task_phase(Map.get(params, "from_task_phase"))

        case dispatch_resume(id, opts) do
          {:ok, _pid} ->
            {:noreply, socket |> put_flash(:info, "Feature #{id} resumed") |> refresh()}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, "Resume failed: #{format_resume_error(reason)}")}
        end
    end
  end

  def handle_event("full_restart", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.escalations, &(&1.id == id)) do
      nil ->
        {:noreply, socket}

      escalation ->
        opts = Keyword.put(test_opts(), :features, [escalation.identity])

        with :ok <- dispatch_resolve(id, opts),
             {:ok, _pid} <- run_unlinked(fn -> Autonomous.run(opts) end) do
          {:noreply,
           socket
           |> put_flash(:info, "Feature #{id} restarted from phase 1; worktree freed")
           |> refresh()}
        else
          {:error, reason} ->
            {:noreply, put_flash(socket, :error, "Restart failed: #{inspect(reason)}")}
        end
    end
  end

  # 029, contracts/operator-surfaces.md Escalations view / facade-api.md
  # `answer/3` — a freeform round's single field. `feature_id`/`seq` travel as
  # hidden fields (never inferred from `@awaiting`, since the round this
  # submit targets must be the one the operator actually saw).
  def handle_event(
        "answer",
        %{"feature_id" => id, "seq" => seq_str, "answers" => answers},
        socket
      ) do
    case Integer.parse(seq_str) do
      {seq, _rest} ->
        case Autonomous.answer(id, seq, answers, via: :console) do
          :ok ->
            {:noreply,
             socket
             |> assign(answer_error: nil)
             |> put_flash(:info, "Answer submitted for #{id}")
             |> refresh()}

          {:error, reason} ->
            {:noreply, assign(socket, answer_error: {id, format_answer_error(reason)})}
        end

      :error ->
        {:noreply, socket}
    end
  end

  # 029 US3 (contracts/operator-surfaces.md Escalations view) — fills the
  # matching `Qn` textarea with its recommended text; purely a display
  # convenience, since a blank field already takes the default at submit
  # time (`AnswerSet.build/2`).
  def handle_event("use_default", %{"feature_id" => id, "qid" => qid, "text" => text}, socket) do
    {:noreply, update(socket, :answer_defaults, &Map.put(&1, {id, qid}, text))}
  end

  def handle_event("select_feature", %{"id" => id}, socket) do
    {:noreply, assign(socket, selected_feature_id: id)}
  end

  def handle_event("close_drawer", _params, socket) do
    {:noreply, assign(socket, selected_feature_id: nil)}
  end

  # 019: a `:parked` run is invisible to `resume/2` — it resolves the run
  # through `Store.current_run_key/1`, which only ever finds an `:in_flight`
  # one, so a raw resume on the very run this page exists to recover from
  # fails `:no_manifest` (the same blind spot `current_run_id/0` above already
  # works around for the *display* half). `continue_run/1` is the parked-run
  # door: it flips `:parked -> :in_flight` under the same `run_id` and then
  # runs exactly the `resume/2` machinery below on the feature that stopped
  # the chain, taking every option this form builds.
  #
  # It always resumes `stopped_by`, though, so a parked run only recovers
  # through the feature that parked it — targeting a different diverted
  # feature would silently apply this operator's guidance to the wrong one.
  # That refuses loudly instead.
  defp dispatch_resume(id, opts) do
    case parked_stopped_by() do
      {:ok, ^id} -> run_unlinked(fn -> Autonomous.continue_run(opts) end)
      {:ok, stopped_by} -> {:error, {:parked_elsewhere, stopped_by}}
      :none -> run_unlinked(fn -> Autonomous.resume(id, opts) end)
    end
  end

  # 019, the same blind spot on the restart half: with a parked run,
  # `resolve/1` requires an explicit `:decision` and refuses
  # `:decision_required` without one — and the fresh `run/1` that follows
  # would be refused too (`preflight_parked_run`), since a parked run is never
  # superseded automatically. A full restart *is* the operator closing the
  # stopped chain out and starting over, so it decides `:end`: the parked run
  # completes as `:ended_by_operator`, the worktree is freed, and the new
  # `run/1` rebuilds from the backlog at `specify`. `end_run/1` answers
  # `{:ok, summary}`, not `:ok`.
  defp dispatch_resolve(id, opts) do
    case parked_stopped_by() do
      :none ->
        Autonomous.resolve(id, opts)

      {:ok, _stopped_by} ->
        case Autonomous.resolve(id, Keyword.put(opts, :decision, :end)) do
          :ok -> :ok
          {:ok, _summary} -> :ok
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp parked_stopped_by do
    repo_id = RepoIdentity.partition(Config.repo())

    case Autonomous.Store.parked_run(repo_id) do
      {:ok, %{stopped_by: stopped_by}} -> {:ok, stopped_by}
      _ -> :none
    end
  end

  defp test_opts do
    case Application.get_env(:autonomous, :console_test_runner) do
      nil -> []
      runner -> [runner: runner]
    end
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(s), do: if(String.trim(s) == "", do: nil, else: s)

  # The submitted ordinal reaches `resume/2` as `:from_task_phase` — an
  # integer, dropped (not overridden) unless the resolved start phase is
  # `:implement` (`Autonomous.resume/2`'s own guard).
  defp maybe_put_task_phase(opts, nil), do: opts
  defp maybe_put_task_phase(opts, ""), do: opts

  defp maybe_put_task_phase(opts, ordinal_str) do
    case Integer.parse(ordinal_str) do
      {n, _rest} -> Keyword.put(opts, :from_task_phase, n)
      :error -> opts
    end
  end

  # The submitted phase, or the card's own default when it is not one of its workflow's.
  defp safe_phase!(phase_str, %{identity: identity, default_phase: default}) do
    case Pipeline.parse(phase_str, identity.workflow) do
      {:ok, p} -> p
      :error -> default
    end
  end

  defp format_resume_error(:no_checkpoint), do: "no checkpoint"
  defp format_resume_error(:corrupt_checkpoint), do: "corrupt checkpoint"
  defp format_resume_error({:unknown_phase, _} = reason), do: Report.format_reason(reason)
  defp format_resume_error({:unknown_feature, id}), do: "unknown feature #{id}"
  defp format_resume_error({:unknown_model, alias}), do: "unknown model #{inspect(alias)}"

  defp format_resume_error({:parked_elsewhere, stopped_by}),
    do:
      "the run is parked at #{stopped_by} — recover that feature first, " <>
        "or close the run out with a full restart"

  defp format_resume_error(:no_parked_run), do: "no parked run to continue"

  defp format_resume_error({:active_run, _pid}),
    do: "a run is already live for this repository — stop it, or retry with force"

  # 026: `:force`'s own drain timed out — distinct wording from the plain
  # active-run refusal above and from a parked-run message; names
  # what is still working so the operator can judge whether it's genuinely
  # stuck before retrying with force again.
  defp format_resume_error({:drain_timeout, stuck}) do
    features = Enum.map_join(stuck, ", ", & &1.feature_id)
    "still working, nothing started: #{features} — retry with force once you're sure it's stuck"
  end

  defp format_resume_error(other), do: inspect(other)

  # ---- awaiting answers (029) ----------------------------------------------

  defp numbered_questions({:numbered, questions}), do: questions
  defp numbered_questions({:freeform, _block}), do: nil

  defp format_answer_error({:stale_round, outcome}), do: "no longer open — #{outcome}"
  defp format_answer_error({:missing_answer, qid}), do: "#{qid} needs an answer"
  defp format_answer_error(:empty_answer), do: "answer cannot be blank"
  defp format_answer_error(:not_awaiting), do: "this feature is no longer awaiting answers"
  defp format_answer_error(other), do: inspect(other)

  defp answer_error_for({id, message}, id), do: message
  defp answer_error_for(_other, _id), do: nil

  defp elapsed_label(started_at),
    do: duration_label(DateTime.diff(DateTime.utc_now(), started_at))

  defp remaining_label(deadline_at) do
    duration_label(max(DateTime.diff(deadline_at, DateTime.utc_now()), 0))
  end

  defp duration_label(seconds) when seconds < 60, do: "#{seconds}s"
  defp duration_label(seconds), do: "#{div(seconds, 60)}m"

  # See TriggerLive's `run_unlinked/1` for why: `run/1` (via `resume/2`)
  # `GenServer.start_link`s the Coordinator linked to its caller, and this
  # view's process outlives the call — an unlinked task decouples the
  # Coordinator's lifetime from this transient LiveView.
  defp run_unlinked(fun) do
    task = Task.Supervisor.async_nolink(Autonomous.RunnerSup, fun)

    case Task.yield(task, Application.get_env(:autonomous, :console_run_wait_ms, @run_wait_ms)) do
      {:ok, result} ->
        result

      {:exit, reason} ->
        {:error, {:controller_unreachable, reason}}

      nil ->
        # Left running; `ignore/1` drops its late reply so it can't reach this view.
        Task.ignore(task)
        {:error, :controller_unreachable}
    end
  end

  # ---- render -------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <div class="view-escalations" data-view="escalations">
      <div class="escalations-intro">
        <div class="escalations-title">Escalations &amp; halts · human-in-the-loop</div>
        <div class="escalations-sub">
          Each diverted feature wrote a checkpoint. Resume restarts at the checkpointed
          phase (keeps completed work); Full restart is a full restart from specify<span :if={
            Enum.any?(@escalations, &(&1.identity.workflow == :bugfix))
          }> (a bug fix: from assess)</span>.
        </div>
      </div>

      <div :if={@awaiting != []} class="escalations-intro" data-awaiting-answers>
        <div class="escalations-title">Awaiting answers · interactive clarify</div>
        <div class="escalations-sub">
          The run stays live — answer to fold your response into the clarify re-run, in the
          same run.
        </div>
      </div>

      <div
        :for={a <- @awaiting}
        id={"awaiting-#{a.feature_id}"}
        class="escalation-card"
        data-awaiting={a.feature_id}
      >
        <div class="escalation-card-head">
          <span class="escalation-title">
            {a.feature_id} <span :if={a.spec_label}>· spec {a.spec_label}</span>
            · round {a.round}/{a.max_rounds} · waited {elapsed_label(a.started_at)} · {remaining_label(
              a.deadline_at
            )} left
          </span>
        </div>

        <div class="escalation-card-body">
          <.form_refusal
            :if={answer_error_for(@answer_error, a.feature_id)}
            label="Answer refused"
            data-error="answer"
          >
            {answer_error_for(@answer_error, a.feature_id)}
          </.form_refusal>

          <form
            id={"answer-form-#{a.feature_id}"}
            phx-submit="answer"
            data-form="answer"
            class="resume-form"
          >
            <input type="hidden" name="feature_id" value={a.feature_id} />
            <input type="hidden" name="seq" value={a.seq} />

            <div :if={numbered_questions(a.questions)} data-questions="numbered">
              <div
                :for={q <- numbered_questions(a.questions)}
                class="clarify-question"
                data-question={q.id}
              >
                <div class="clarify-question-text">{q.id}: {q.text}</div>
                <div :if={q.context} class="clarify-question-context">{q.context}</div>
                <div :if={q.options != []} class="clarify-question-options">
                  <span :for={opt <- q.options} class="run-context-chip">{opt}</span>
                </div>
                <label class="field-label">
                  Answer
                  <textarea
                    name={"answers[#{q.id}]"}
                    phx-debounce="200"
                    class="resume-textarea"
                    data-field={"answer-#{q.id}"}
                  >{Map.get(@answer_defaults, {a.feature_id, q.id}, "")}</textarea>
                </label>
                <div :if={q.recommended} class="clarify-question-recommended">
                  <button
                    type="button"
                    phx-click="use_default"
                    phx-value-feature_id={a.feature_id}
                    phx-value-qid={q.id}
                    phx-value-text={q.recommended}
                    class="btn-secondary"
                    data-action={"use-recommended-#{a.feature_id}-#{q.id}"}
                  >
                    Use recommended
                  </button>
                  <span class="action-hint">
                    Recommended: {q.recommended} — a blank field takes this default
                  </span>
                </div>
              </div>
            </div>

            <div :if={!numbered_questions(a.questions)}>
              <div class="clarify-block" data-clarify>
                <pre>{a.questions_raw}</pre>
              </div>
              <label class="field-label">
                Answer
                <textarea
                  name="answers[*]"
                  phx-debounce="200"
                  class="resume-textarea"
                  data-field="answer"
                ></textarea>
              </label>
            </div>

            <div class="escalation-actions">
              <div class="escalation-action">
                <button
                  type="submit"
                  class="btn-primary"
                  data-action={"answer-#{a.feature_id}"}
                >
                  answer/3
                </button>
                <span class="action-hint">
                  re-runs clarify with this answer, in the same run
                </span>
              </div>
            </div>
          </form>
        </div>
      </div>

      <div :if={@escalations == []} class="empty-state escalation-empty" data-state="all-clear">
        <p class="empty-state-title">No open escalations</p>
        <p>The clarify and analyze gates are clear. All in-flight features are draining normally.</p>
      </div>

      <div
        :for={e <- @escalations}
        id={"escalation-#{e.id}"}
        class="escalation-card"
        data-escalation={e.id}
        data-status={status_class(e.feature.status)}
      >
        <div
          class="escalation-card-head"
          data-status={status_class(e.feature.status)}
          phx-click="select_feature"
          phx-value-id={e.id}
        >
          <span class="escalation-dot" data-status={status_class(e.feature.status)}></span>
          <span class="escalation-title">
            {e.id} <span :if={e.feature.slug}>· {e.feature.slug}</span>
            · spec {Feature.spec_label(e.identity) || "not allocated"}
          </span>
          <.status_pill status={e.feature.status} />
          <span :if={e.divert_reason} class="escalation-reason" data-divert-reason>
            reason: {reason_text(e.divert_reason)}
          </span>
        </div>

        <div class="escalation-card-body">
          <div
            :if={DeclaredCapabilityView.items(e.divert_reason) != []}
            class="run-context declared-capabilities"
            data-declared-capabilities
          >
            <span
              :for={item <- DeclaredCapabilityView.items(e.divert_reason)}
              class="run-context-chip"
            >
              {item.name} → {item.key}
            </span>
            <span class="declared-capability-note">
              declared in this image — check where the image puts it before changing
              <code>.autonomous.toml</code>
            </span>
          </div>

          <div :if={e.checkpoint} class="checkpoint-box" data-checkpoint="ok">
            <div class="checkpoint-box-label">
              <span class="checkpoint-dot"></span> CHECKPOINT
            </div>
            <dl class="checkpoint-fields">
              <dt>last_phase</dt>
              <dd>{e.checkpoint.phase}</dd>
              <dt>status</dt>
              <dd>{e.checkpoint.status}</dd>
              <dt>session_id</dt>
              <dd>{e.checkpoint.session_id || "—"}</dd>
              <dt>reason</dt>
              <dd>{reason_text(e.checkpoint.reason)}</dd>
            </dl>

            <div class="run-context-label" data-resume-scope-note>
              Resuming continues the whole run — every other feature the run
              recorded keeps its state and dependents release automatically
              as prerequisites complete (016).
            </div>

            <div :if={e.run_context} class="run-context-label">
              RUN_CONTEXT · resume re-executes under recorded run shape
            </div>
            <div :if={e.run_context} class="run-context" data-run-context>
              <span :for={{k, v} <- e.run_context} class="run-context-chip">
                {k}=<span>{format_value(v)}</span>
              </span>
            </div>

            <div
              :if={auto_remediation_summary(e.checkpoint)}
              class="run-context-label"
              data-auto-remediation
            >
              {auto_remediation_summary(e.checkpoint)}
            </div>
          </div>

          <p :if={is_nil(e.checkpoint)} class="checkpoint-box checkpoint-error" data-checkpoint="absent">
            No usable checkpoint — full restart only.
          </p>

          <div :if={e.clarify} class="clarify-block" data-clarify>
            <pre>{e.clarify}</pre>
          </div>

          <form
            :if={e.checkpoint}
            id={"resume-form-#{e.id}"}
            phx-submit="resume"
            data-form="resume"
            class="resume-form"
          >
            <input type="hidden" name="feature_id" value={e.id} />
            <label class="field-label">
              :prompt (optional operator guidance; blank defaults to none)
              <textarea name="prompt" phx-debounce="200" class="resume-textarea"></textarea>
            </label>
            <label class="field-label">
              :from (start phase; defaults to the checkpointed phase)
              <select name="from" class="console-input">
                <option
                  :for={p <- Pipeline.phases(e.identity.workflow)}
                  value={p}
                  selected={p == e.default_phase}
                >
                  {p}
                </option>
              </select>
            </label>
            <label :if={e.task_phase_picker} class="field-label" data-field="task-phase-picker">
              Starting task-phase
              <select name="from_task_phase" class="console-input" data-field="task-phase">
                <option
                  :for={tp <- e.task_phase_picker.task_phases}
                  value={tp.ordinal}
                  selected={tp.ordinal == e.task_phase_picker.default_ordinal}
                >
                  {task_phase_label(tp, e.task_phase_picker.total)}
                </option>
              </select>
              <span :if={e.task_phase_picker.weak_match?} class="field-hint" data-weak-match>
                matched by a weaker-than-number rule — the task list was renumbered
              </span>
            </label>
            <label class="field-label">
              Remediation (runs once, before the start phase — leave blank to skip)
              <textarea
                name="remediation_prompt"
                phx-debounce="200"
                class="resume-textarea"
                data-field="remediation-prompt"
              ></textarea>
            </label>
            <label class="field-label">
              Remediation model
              <select name="remediation_model" class="console-input" data-field="remediation-model">
                <option value="">Default ({e.default_phase}'s own model)</option>
                <option :for={m <- @remediation_models} value={m}>{m}</option>
              </select>
            </label>
            <div class="escalation-actions">
              <div class="escalation-action">
                <button type="submit" class="btn-primary" data-action={"resume-#{e.id}"}>
                  resume/2
                </button>
                <span class="action-hint">
                  continues at {e.default_phase} — keeps completed work
                </span>
              </div>
              <div class="escalation-action">
                <button
                  type="button"
                  phx-click="full_restart"
                  phx-value-id={e.id}
                  class="btn-secondary"
                  data-action={"full-restart-#{e.id}"}
                >
                  resolve/1
                </button>
                <span class="action-hint">
                  restarts from {Pipeline.first(e.identity.workflow)} — discards the checkpoint, frees the worktree
                </span>
              </div>
              <a href={transcript_href(@run_id, e)} class="btn-secondary" data-action={"transcript-#{e.id}"}>
                Read {phase_label(e)}.md
              </a>
            </div>
          </form>

          <div :if={is_nil(e.checkpoint)} class="escalation-actions">
            <div class="escalation-action">
              <button
                type="button"
                phx-click="full_restart"
                phx-value-id={e.id}
                class="btn-secondary"
                data-action={"full-restart-#{e.id}"}
              >
                resolve/1
              </button>
              <span class="action-hint">
                restarts from {Pipeline.first(e.identity.workflow)} — discards the checkpoint, frees the worktree
              </span>
            </div>
            <a href={transcript_href(@run_id, e)} class="btn-secondary" data-action={"transcript-#{e.id}"}>
              Read {phase_label(e)}.md
            </a>
          </div>
        </div>
      </div>

      <.feature_drawer
        :if={@selected_feature_id}
        feature_id={@selected_feature_id}
        feature={
          Enum.find_value(@escalations, &(&1.id == @selected_feature_id && &1.feature))
        }
        on_close="close_drawer"
      />
    </div>
    """
  end

  # 067: an annotated missing-dependency reason reads as names only (the annotation has its
  # own line); every other reason renders as before.
  defp reason_text(reason),
    do:
      BugfixOutcome.describe(reason) || DeclaredCapabilityView.reason_line(reason) ||
        DeadlineOutcome.describe(reason) || format_value(reason)

  # What the loop already tried, read from the checkpoint's optional
  # `analyze_remediation` key (017, SC-005) — so a reviewer sees the attempt
  # budget without opening raw agent logs. The per-attempt transcripts
  # themselves are reachable through the existing transcripts link below.
  # Absent for every pre-017 checkpoint and for any feature whose loop made no
  # attempt.
  defp auto_remediation_summary(%{analyze_remediation: %{} = r}) do
    with used when is_integer(used) <- Map.get(r, :attempts_used),
         limit when is_integer(limit) <- Map.get(r, :limit) do
      "auto-remediation: #{used}/#{limit} attempts #{verb(used, limit)}" <>
        " (threshold #{Map.get(r, :threshold) || "?"})"
    else
      _ -> nil
    end
  end

  defp auto_remediation_summary(_checkpoint), do: nil

  defp verb(used, limit) when used >= limit, do: "exhausted"
  defp verb(_used, _limit), do: "spent"

  defp task_phase_label(%TaskPhase{} = tp, total) do
    mark = if TaskPhase.complete?(tp), do: " ✓", else: ""
    "#{pad_ordinal(tp.ordinal)}/#{pad_ordinal(total)} · #{tp.number}: #{tp.title}#{mark}"
  end

  defp phase_label(e), do: to_string(e.default_phase)

  # Run-scoped attempt reference (018, contracts/console-runs.md Navigation) —
  # `TranscriptsLive` resolves the latest attempt for this feature/phase
  # within the run rather than reading a file path directly.
  defp transcript_href(nil, e), do: "/transcripts?feature=#{e.id}&phase=#{e.default_phase}"

  defp transcript_href(run_id, e),
    do: "/transcripts?run_id=#{run_id}&feature=#{e.id}&phase=#{e.default_phase}"
end
