defmodule Autonomous.Web.RunDetailLive do
  @moduledoc """
  US3 — Run Detail (`/runs/:run_id`, 018 contracts/console-runs.md): one
  run's full record — settings, amendments, and per feature its phase
  attempts (execution order), escalations, remediation attempts, and
  checkpoint — from one place, without hunting across worktree/transcript
  directories. Calls `Autonomous.run_detail/2` and, only when the
  operator opens a specific attempt, `transcript/1` (FR-036, SC-009) — no
  query logic of its own (FR-030c).

  Actions: export the run (`export_run/3`, written under
  `<autonomous_root>/exports/`) and annotate an open escalation
  (`resolve_escalation/2`, FR-026 — records a resolution, never deletes the
  entry). Recovery itself is *not* an action here: a diverted feature's
  checkpoint links to `/escalations`, which owns `resume/2` and full restart.
  """

  use Autonomous.Web, :live_view

  alias Autonomous.{
    BugfixOutcome,
    DeadlineOutcome,
    Config,
    ConsoleProjection,
    Cost,
    HarnessCatalog,
    PublishOutcome,
    SettingSource
  }

  alias Autonomous.Web.{RunSettingsView, RunStateView, TranscriptMarkup}

  @impl true
  def mount(%{"run_id" => run_id}, _session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(Autonomous.PubSub, ConsoleProjection.topic())
    end

    {:ok,
     socket
     |> assign(
       page_title: "Run #{run_id}",
       current_path: "/runs",
       run_id: run_id,
       transcript: nil,
       live_sessions: Autonomous.Conversation.live_by_feature()
     )
     |> refresh()}
  end

  @impl true
  def handle_info({:console, event, payload}, socket)
      when event in [:conversation_opened, :conversation_closed] do
    {:noreply,
     socket
     |> update(:live_sessions, &Autonomous.Conversation.apply_console_event(&1, event, payload))
     |> refresh()}
  end

  def handle_info({:console, _kind, _payload}, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket) do
    case Autonomous.run_detail(socket.assigns.run_id) do
      {:ok, detail} -> assign(socket, detail: detail, error: nil)
      {:error, reason} -> assign(socket, detail: nil, error: reason)
    end
  end

  @impl true
  # The row's Transcript button is a disclosure, not a one-way open: clicking
  # the attempt whose transcript is already showing collapses it. The panel
  # therefore needs no close affordance of its own — the control that opened it
  # is the control that closes it, and it stays on the row it belongs to.
  def handle_event("toggle_transcript", %{"ref" => ref}, socket) do
    if showing?(socket, ref) do
      {:noreply, assign(socket, transcript: nil)}
    else
      attempt_id = decode_attempt_ref(socket.assigns.run_id, ref)

      transcript =
        case Autonomous.transcript(attempt_id) do
          {:ok, t} -> Map.from_struct(t)
          {:error, reason} -> %{error: reason}
        end

      {:noreply, assign(socket, transcript: Map.put(transcript, :ref, ref))}
    end
  end

  def handle_event("resolve_escalation", %{"ref" => ref} = params, socket) do
    escalation_id = decode_escalation_ref(socket.assigns.run_id, ref)
    note = blank_to_nil(Map.get(params, "note"))

    case Autonomous.resolve_escalation(escalation_id, note: note) do
      :ok ->
        {:noreply, socket |> put_flash(:info, "Escalation resolved") |> refresh()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Resolve failed: #{inspect(reason)}")}
    end
  end

  def handle_event("export", _params, socket) do
    dir = Path.join(Config.autonomous_root(), "exports")
    File.mkdir_p!(dir)
    path = Path.join(dir, "#{socket.assigns.run_id}-#{System.system_time(:second)}.json")

    case Autonomous.export_run(socket.assigns.run_id, path) do
      {:ok, path} ->
        {:noreply, put_flash(socket, :info, "Exported to #{path}")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Export failed: #{inspect(reason)}")}
    end
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(s), do: if(String.trim(s) == "", do: nil, else: s)

  # ---- attempt / escalation ref encoding -----------------------------------
  #
  # `attempt_id`/escalation `id` are repo-scoped tuples; the page already
  # knows `repo_id`/`run_id` (they're this page's own scope), so the wire
  # format carries only the parts a click can't already supply.

  # 040: one cell per attempt, from the recorded refs only (no file I/O). `nil`
  # is an attempt recorded before the feature; several refs are the sessions of
  # a retried phase, one link each.
  attr(:refs, :any, required: true)
  attr(:link, :any, required: true, doc: "fn session_index -> href")

  defp conversation_cell(%{refs: nil} = assigns) do
    ~H"""
    <span data-conversation-status="pre_040">not recorded (pre-040)</span>
    """
  end

  defp conversation_cell(%{refs: []} = assigns) do
    ~H"""
    <span data-conversation-status="none">&mdash;</span>
    """
  end

  defp conversation_cell(assigns) do
    ~H"""
    <span :for={{ref, i} <- Enum.with_index(@refs)} class="conversation-ref" data-conversation-status={ref.status}>
      <a
        :if={ref.status in [:captured, :partial]}
        href={@link.(i)}
        class="btn-link"
        data-conversation-link
      >
        <%= if length(@refs) > 1 do %>session {i + 1} &middot; {ref.status}<% else %>{ref.status}<% end %>
      </a>
      <span :if={ref.status == :not_captured}>
        <%= if length(@refs) > 1 do %>session {i + 1} &middot; <% end %>not_captured
      </span>
      <span :if={ref.status != :captured and ref.reason}>
        &mdash; {Autonomous.Report.format_reason(ref.reason)}
      </span>
    </span>
    """
  end

  defp conversation_link(run_id, feature_id, attempt_index) do
    fn session ->
      "/transcripts?" <>
        URI.encode_query(%{
          "run_id" => run_id,
          "feature" => feature_id,
          "attempt" => attempt_index,
          "session" => session
        })
    end
  end

  defp attempt_ref(attempt),
    do: "#{attempt.feature_key |> elem(2)}::#{attempt.phase}::#{attempt.ordinal}"

  defp decode_attempt_ref(run_id, ref) do
    [feature_id, phase, ordinal] = String.split(ref, "::", parts: 3)
    {repo_id(), run_id, feature_id, safe_atom(phase), String.to_integer(ordinal)}
  end

  defp escalation_ref(escalation), do: "#{escalation.feature_id}::#{escalation.id |> elem(3)}"

  defp decode_escalation_ref(run_id, ref) do
    [feature_id, ordinal] = String.split(ref, "::", parts: 2)
    {repo_id(), run_id, feature_id, String.to_integer(ordinal)}
  end

  # One transcript is open at a time, keyed by its attempt ref — the same
  # predicate the row's disclosure state and the toggle handler both read, so
  # the button's `aria-expanded` cannot drift from what is actually rendered.
  defp showing?(%{assigns: assigns}, ref), do: showing?(assigns, ref)
  defp showing?(%{transcript: %{ref: ref}}, ref), do: true
  defp showing?(_assigns, _ref), do: false

  defp repo_id, do: Autonomous.RepoIdentity.partition(Config.repo())

  defp safe_atom(s), do: String.to_existing_atom(s)

  # ---- resolution + recovery affordances ------------------------------------

  # `resolve_escalation/2` (FR-026) records `by` and `note` alongside
  # `resolved_at`, but only the timestamp was ever rendered — the operator's
  # own account of *why* they closed the escalation was reachable nowhere but
  # `Store.Export`'s JSON. Surfaced here so the console shows what it stores.
  defp resolution_detail(%{resolution: %{} = resolution}) do
    for key <- [:by, :note],
        value = blank_to_nil(to_string(Map.get(resolution, key) || "")),
        do: {key, value}
  end

  defp resolution_detail(_escalation), do: []

  # This page is the post-mortem, not a control surface: recovery forms live
  # once, on `/escalations` (018, T046-T050). A diverted feature's checkpoint
  # links out to them rather than duplicating `resume/2`'s guidance,
  # start-phase override, and task-phase picker in a second LiveView —
  # `FeatureDrawerComponent` links out from the drawer for the same reason.
  defp diverted?(%{status: status}), do: status in [:escalated, :halted, :failed]
  defp diverted?(_feature), do: false

  # ---- attachments (047) --------------------------------------------------

  defp attachment_rows(f), do: Autonomous.Web.AttachmentsView.rows(f)

  # ---- issue (051) ----------------------------------------------------------

  defp issue_row(f), do: Autonomous.Web.IssueView.row(f)

  # ---- advanced-with-findings (021, contracts/advanced-record.md §4.2) ------

  # 072: `ci`, or `environment postgres` — the category the check was deferred under.
  defp verify_kind(%{category: category} = check) do
    label = category |> to_string() |> String.replace("_", "-")

    case Map.get(check, :subject) do
      subject when subject in [nil, ""] -> label
      subject -> "#{label} #{subject}"
    end
  end

  defp finding_severity(finding), do: Map.get(finding, "severity", "unknown")

  defp finding_text(finding),
    do: Map.get(finding, "title") || Map.get(finding, "detail") || inspect(finding)

  # ---- interactive clarify round history (029, FR-015) -----------------------

  defp clarify_answer_text({:typed, text}), do: text
  defp clarify_answer_text({:default, text}), do: text
  defp clarify_answer_text(_other), do: ""

  defp clarify_outcome_label(:timed_out), do: "timed out"
  defp clarify_outcome_label(:breaker), do: "breaker"
  defp clarify_outcome_label(:drained), do: "drained"
  defp clarify_outcome_label(:interrupted), do: "interrupted"
  defp clarify_outcome_label(other), do: to_string(other)

  defp clarify_exhausted_evidence(f) do
    Enum.find_value(f.escalations, fn
      %{reason: {:needs_human, :rounds_exhausted}, evidence: evidence} -> evidence
      _ -> nil
    end)
  end

  defp clarify_exhausted_label(f) do
    max_rounds = f.clarify_rounds |> List.last() |> Map.get(:max_rounds)
    "rounds exhausted — #{clarify_exhausted_evidence(f).rounds_used} of #{max_rounds} used"
  end

  # ---- render ---------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <div class="view-run-detail" data-view="run-detail">
      <p :if={@error} class="field-error" data-error={format_value(@error)}>
        Run {@run_id} unavailable ({format_value(@error)}).
      </p>

      <div :if={@detail} data-run-detail={@run_id}>
        <.run_header
          run={@detail.run}
          settings={@detail.settings}
          sources={Map.get(@detail, :sources)}
          amendments={@detail.amendments}
        />

        <div class="run-detail-actions">
          <button type="button" phx-click="export" class="btn-secondary" data-action="export">
            Export run
          </button>
        </div>

        <div :for={f <- @detail.features} class="escalation-card" data-feature={f.feature_id}>
          <div class="escalation-card-head">
            <span class="escalation-title">
              {f.feature_id} · {f.slug} · spec {spec_label(f.spec_number)}
            </span>
            <.status_pill status={f.status} />
            <span :if={bugfix_attempt(f)} class="run-context-chip" data-workflow="bugfix">
              bug fix · attempt {bugfix_attempt(f)}
            </span>
            <a
              :if={Map.get(@live_sessions, f.feature_id)}
              href={"/live/" <> Map.get(@live_sessions, f.feature_id)}
              class="live-session-link"
              data-live-session={Map.get(@live_sessions, f.feature_id)}
            >
              <span class="transcript-live" data-live="true"></span>
              live session
            </a>
            <span :if={f.terminal_reason not in [nil, :done]} class="escalation-reason">
              reason: {format_reason(f.terminal_reason)}
            </span>
          </div>

          <div class="escalation-card-body">
            <table class="backlog-table" data-table="phase-attempts">
              <thead>
                <tr>
                  <th>Phase</th>
                  <th>Outcome</th>
                  <th>Model</th>
                  <th>Harness</th>
                  <th>Cost</th>
                  <th>Duration</th>
                  <th>Started</th>
                  <th>Conversation</th>
                  <th></th>
                </tr>
              </thead>
              <tbody>
                <%= for {a, attempt_index} <- Enum.with_index(f.phase_attempts) do %>
                  <tr data-attempt={attempt_ref(a)}>
                    <td>{a.phase} #{pad_ordinal(a.ordinal)}{attempt_suffix(a)}</td>
                    <td>{a.outcome}</td>
                    <td data-model={a.model}>{a.model}</td>
                    <td data-harness={attempt_harness(a)}>{attempt_harness_label(a)}</td>
                    <td data-cost-kind={Map.get(a, :cost_kind)}>
                      ${format_money(a.cost_usd)}{cost_kind_suffix(a)}
                    </td>
                    <td>{format_elapsed(a.duration_ms)}</td>
                    <td>{format_datetime(a.started_at)}</td>
                    <td data-conversation-cell>
                      <.conversation_cell
                        refs={Map.get(a, :conversations)}
                        link={conversation_link(@run_id, f.feature_id, attempt_index)}
                      />
                    </td>
                    <td>
                      <button
                        type="button"
                        phx-click="toggle_transcript"
                        phx-value-ref={attempt_ref(a)}
                        class="btn-link"
                        data-action={"transcript-#{attempt_ref(a)}"}
                        aria-expanded={to_string(showing?(assigns, attempt_ref(a)))}
                      >
                        Transcript
                      </button>
                    </td>
                  </tr>
                  <tr
                    :if={@transcript && @transcript.ref == attempt_ref(a)}
                    class="transcript-row"
                    data-transcript-row={attempt_ref(a)}
                  >
                    <td colspan="9">
                      <div class="transcript-panel" data-transcript={@transcript.ref}>
                        <div class="checkpoint-box-label">Transcript</div>
                        <p :if={@transcript[:error]} class="field-error">
                          {format_value(@transcript.error)}
                        </p>
                        <div :if={@transcript[:body]} class="transcript-body">
                          {TranscriptMarkup.render(@transcript.body)}
                        </div>
                      </div>
                    </td>
                  </tr>
                <% end %>
                <tr :if={f.phase_attempts == []} data-attempts-empty>
                  <td colspan="9" class="cell-empty">no phase attempts yet</td>
                </tr>
              </tbody>
            </table>

            <div :if={f.checkpoint} class="checkpoint-box" data-checkpoint="ok">
              <div class="checkpoint-box-label"><span class="checkpoint-dot"></span> CHECKPOINT</div>
              <dl class="checkpoint-fields">
                <dt>phase</dt>
                <dd>{f.checkpoint.phase}</dd>
                <dt>status</dt>
                <dd>{f.checkpoint.status}</dd>
                <dt>reason</dt>
                <dd>{BugfixOutcome.describe(f.checkpoint.reason) || DeadlineOutcome.describe(f.checkpoint.reason) || format_value(f.checkpoint.reason)}</dd>
              </dl>
              <a
                :if={diverted?(f)}
                href={"/escalations#escalation-#{f.feature_id}"}
                class="btn-secondary"
                data-action="run-detail-resume"
              >
                resume/2 from checkpoint
              </a>
            </div>

            <div :if={f.remediation_attempts != []} data-remediation-attempts>
              <div class="run-context-label">Remediation attempts</div>
              <div :for={r <- f.remediation_attempts} class="run-context" data-remediation={r.ordinal}>
                <span class="run-context-chip">
                  #{pad_ordinal(r.ordinal)} severity=<span>{r.max_severity}</span>
                  outcome=<span>{r.outcome}</span>
                  limit=<span>{r.attempt_limit}</span>
                  threshold=<span>{r.threshold}</span>
                  cost=<span>${format_money(r.cost_usd)}</span>
                </span>
              </div>
            </div>

            <div :if={f.clarify_rounds != []} data-clarify-rounds>
              <div class="run-context-label">Interactive clarify</div>
              <div :for={r <- f.clarify_rounds} class="clarify-block" data-round={r.round}>
                <div>
                  round {r.round}/{r.max_rounds} · asked {format_datetime(r.started_at)}
                </div>
                <details>
                  <summary>questions</summary>
                  <pre>{r.questions_raw}</pre>
                </details>
                <div :if={r.outcome == :answered}>
                  <div :for={{qid, ans} <- r.answers || %{}} class="run-context">
                    <span class="run-context-chip">
                      {qid}: {clarify_answer_text(ans)}
                      <span :if={match?({:default, _}, ans)}>(accepted recommended)</span>
                    </span>
                  </div>
                  <div class="field-hint">
                    answered {format_datetime(r.answered_at)} via {r.answered_via}
                  </div>
                </div>
                <span :if={r.outcome not in [:answered, :open]} class="badge badge-neutral">
                  {clarify_outcome_label(r.outcome)}
                </span>
              </div>

              <div :if={clarify_exhausted_evidence(f)} class="clarify-block" data-round="exhausted">
                {clarify_exhausted_label(f)}
              </div>
            </div>

            <div :if={row = issue_row(f)} data-issue>
              <div class="run-context-label">Issue</div>
              <div class="issue-row">
                <a :if={row.url} class="issue-number" href={row.url}>{row.number}</a>
                <span :if={!row.url} class="issue-number">{row.number}</span>
                <span class="issue-title cell-truncate" title={row.title}>{row.title}</span>
              </div>
            </div>

            <div :if={attachment_rows(f) != []} data-attachments>
              <div class="run-context-label">Attachments</div>
              <div :for={row <- attachment_rows(f)} class="attachment-row" data-attachment-row>
                <span class="attachment-name">{row.original_name}</span>
                <span :if={row.renamed?} class="attachment-meta">stored as {row.stored_name}</span>
                <span class="attachment-meta">{row.media_type}</span>
                <span class="attachment-meta">{row.size}</span>
                <span class="attachment-meta">{row.location}</span>
                <span class="attachment-meta" title={row.sha}>sha256 {row.sha_short}</span>
              </div>
              <div class="attachment-meta">branch: {f.branch}</div>
            </div>

            <div :if={Map.get(f, :bugfix_outcomes, []) not in [nil, []]} data-bugfix-outcomes>
              <div class="run-context-label">Earlier attempts</div>
              <ul class="bugfix-outcomes">
                <li
                  :for={o <- f.bugfix_outcomes}
                  data-attempt={o.attempt}
                  data-refix={o.refix}
                  data-route={o.route}
                >
                  {BugfixOutcome.outcome_text(o, :detail)}
                </li>
              </ul>
            </div>

            <div :if={Map.get(f, :verify_after_merge)} data-verify-after-merge>
              <div class="run-context-label">Verify after merge</div>
              <div :for={c <- f.verify_after_merge.checks} class="run-context" data-verify-check>
                <span class="run-context-chip">{c.check}</span>
                <span class="run-context-chip" data-verify-category>{verify_kind(c)}</span>
                <span class="verify-reason">{c.reason}</span>
              </div>
            </div>

            <div :if={f.advanced_with_findings} data-advanced-with-findings>
              <div class="run-context-label">Advanced with unresolved findings</div>
              <div class="run-context">
                <span class="run-context-chip">
                  auto_remediation_exhaustion_policy: {f.advanced_with_findings.policy}
                </span>
                <span class="run-context-chip">
                  attempts: {f.advanced_with_findings.attempts_used}/{f.advanced_with_findings.attempt_limit}
                </span>
                <span class="run-context-chip">threshold: {f.advanced_with_findings.threshold}</span>
              </div>
              <div
                :for={finding <- f.advanced_with_findings.findings}
                class="run-context"
                data-severity={finding_severity(finding)}
              >
                <span class="run-context-chip">
                  {finding_severity(finding)} — {finding_text(finding)}
                </span>
              </div>
            </div>

            <div :if={f.escalations != []} data-escalations>
              <div class="run-context-label">Escalations</div>
              <div
                :for={e <- f.escalations}
                class="clarify-block"
                data-escalation={escalation_ref(e)}
              >
                <div>
                  {e.kind} at {e.phase}
                  <span :if={e.severity}>· severity {e.severity}</span>
                  <span :if={e.resolution} class="badge badge-neutral" data-marker="resolved">
                    resolved {format_datetime(e.resolution[:resolved_at])}
                  </span>
                </div>
                <pre>reason: {format_value(e.reason)} / evidence: {format_value(e.evidence)}</pre>

                <div
                  :if={resolution_detail(e) != []}
                  class="run-context"
                  data-resolution={escalation_ref(e)}
                >
                  <span :for={{label, value} <- resolution_detail(e)} class="run-context-chip">
                    {label}: <span>{value}</span>
                  </span>
                </div>

                <form
                  :if={!e.resolution}
                  phx-submit="resolve_escalation"
                  class="resume-form"
                  data-form={"resolve-#{escalation_ref(e)}"}
                >
                  <input type="hidden" name="ref" value={escalation_ref(e)} />
                  <label class="field-label">
                    Note
                    <textarea name="note" phx-debounce="200" class="resume-textarea"></textarea>
                  </label>
                  <button type="submit" class="btn-primary" data-action={"resolve-#{escalation_ref(e)}"}>
                    &check; resolve_escalation/2
                  </button>
                  <span class="action-hint">
                    records this note against the escalation — does not restart the feature
                  </span>
                </form>
              </div>
            </div>
          </div>
        </div>
      </div>
    </div>
    """
  end

  # 033 R1: these attrs belong to `run_header/1`. Declared above a different
  # function they made LiveView wrap `settings_chips/1` as a component, which
  # leaked its `__given__` bookkeeping key onto the page.
  attr(:run, :map, required: true)
  attr(:settings, :map, required: true)
  attr(:sources, :map, default: nil)
  attr(:amendments, :list, required: true)

  defp run_header(assigns) do
    ~H"""
    <div class="escalations-intro" data-run-header>
      <div class="escalations-title">
        Run {@run.run_id}
        <span :if={not @run.record_complete?} class="badge badge-warn" data-marker="incomplete">
          incomplete
        </span>
      </div>
      <div class="escalations-sub">
        <span class="status-chip" data-status={RunStateView.status(@run.state)} data-marker="state">
          {RunStateView.label(@run.state)}
        </span>
        <span
          :if={@run.outcome}
          class="status-chip"
          data-status={RunStateView.status(@run.outcome)}
          data-marker="outcome"
        >
          {RunStateView.label(@run.outcome)}
        </span>
        <span :if={!@run.outcome}>—</span>
        · started {format_datetime(@run.started_at)}
        · {format_elapsed(@run.duration_ms)} · ${format_money(@run.spend_usd)}
        <span :if={@run.halt_reason}>· halted: {format_value(@run.halt_reason)}</span>
        <span :if={@run.stopped_by} data-marker="stopped-by">
          · stopped at {@run.stopped_by} ({format_reason(@run.stopped_reason)})
        </span>
      </div>

      <div :if={@run.continue_restore_failure} data-marker="continue-restore-failure">
        <div class="run-context-label">
          continue_run/1 refused and could not restore the run to parked
        </div>
        <div class="run-context" data-status="failed">
          <span class="run-context-chip">refusal: {@run.continue_restore_failure.refusal}</span>
          <span class="run-context-chip">
            restore error: {@run.continue_restore_failure.restore_error}
          </span>
          <span class="run-context-chip">
            at: {DateTime.to_iso8601(@run.continue_restore_failure.at)}
          </span>
        </div>
        <div class="escalations-sub">
          The run is in flight with nothing running. Recover with <span class="run-context-chip">resume/2</span>.
        </div>
      </div>

      <div class="record-block" data-run-settings>
        <div class="record-block-label">run settings</div>
        <dl class="record-block-fields">
          <%= for {key, value, source} <- RunSettingsView.rows(@settings, @sources) do %>
            <dt>{key}</dt>
            <dd data-source={source && Atom.to_string(source)}>
              {value}
              <span :if={source} class="run-context-chip" data-source-label>
                {SettingSource.label(source)}
              </span>
            </dd>
          <% end %>
        </dl>
      </div>

      <div :if={@amendments != []} data-amendments>
        <div class="run-context-label">Amendments</div>
        <div :for={a <- @amendments} class="run-context" data-amendment={a.ordinal}>
          <span class="run-context-chip">
            #{pad_ordinal(a.ordinal)} {format_datetime(a.effective_at)} after=<span>{format_value(a.effective_after)}</span>
            changes=<span>{format_value(a.changes)}</span>
          </span>
        </div>
      </div>
    </div>
    """
  end

  defp format_datetime(nil), do: "—"
  defp format_datetime(%DateTime{} = dt), do: Calendar.strftime(dt, "%Y-%m-%d %H:%M:%S")

  # Same zero-padding as `Feature.spec_label/1` — this feature row comes from
  # a store query (a plain map), not a `%Feature{}` struct, so the accessor
  # itself doesn't apply here. "not allocated" before the feature has run its
  # first phase (022).
  defp spec_label(nil), do: "not allocated"
  defp spec_label(n) when is_integer(n), do: String.pad_leading(Integer.to_string(n), 3, "0")

  # `{:empty_checkpoint, phase}` (net two) reads distinctly from
  # `{:missing_artifact, phase, artifact}` — same phase, different failure:
  # the phase committed no change at all, vs. it wrote something that isn't
  # the named artifact. A publish-failed/branch-drift reason (027) renders via
  # `PublishOutcome.describe/1`, tried first. Every other reason renders as
  # before (FR-013).
  defp format_reason(reason),
    do:
      PublishOutcome.describe(reason) || BugfixOutcome.describe(reason) ||
        DeadlineOutcome.describe(reason) || format_legacy_reason(reason)

  defp format_legacy_reason({:empty_checkpoint, phase}), do: "#{phase} committed no change"

  defp format_legacy_reason({:needs_human, {:missing_dependencies, _}} = reason),
    do: Autonomous.Report.format_reason(reason)

  defp format_legacy_reason({:needs_human, {:missing_dependencies, _, _}} = reason),
    do: Autonomous.Report.format_reason(reason)

  defp format_legacy_reason({:backgrounded_command, _, _} = reason),
    do: Autonomous.Report.format_reason(reason)

  defp format_legacy_reason({:session_died, _, %{kind: _, excerpt: _}} = reason),
    do: Autonomous.Report.format_reason(reason)

  defp format_legacy_reason({:untrusted_workspace, _, %{kinds: _}} = reason),
    do: Autonomous.Report.format_reason(reason)

  defp format_legacy_reason(reason), do: inspect(reason)

  # 065: a figure that is not a provider-reported one says how it was known. A reported
  # (`:actual`) or pre-065 record renders exactly as before.
  # 070: the latest attempt of a bug fix (`nil` for a spec-driven feature).
  defp bugfix_attempt(%{workflow: :bugfix} = feature) do
    attempts = for %{bugfix_attempt: n} <- feature.phase_attempts, is_integer(n), do: n
    Enum.max(attempts, fn -> 1 end)
  end

  defp bugfix_attempt(_feature), do: nil

  defp attempt_suffix(%{bugfix_attempt: n}) when is_integer(n), do: " · attempt #{n}"
  defp attempt_suffix(_attempt), do: ""

  # 066: the harness an attempt ran on. A row written before 066 (no key, or `nil`) ran on the
  # built-in default harness, the only one that existed.
  defp attempt_harness(attempt),
    do: Map.get(attempt, :harness) || HarnessCatalog.default_name()

  # An attempt of a harness this build no longer ships shows its recorded name.
  defp attempt_harness_label(attempt) do
    name = attempt_harness(attempt)

    case HarnessCatalog.fetch(name) do
      {:ok, description} -> description.label
      _ -> name
    end
  end

  defp cost_kind_suffix(attempt) do
    case Map.get(attempt, :cost_kind) do
      kind when kind in [:tokens, :estimate] -> " (#{Cost.label(kind)})"
      _ -> ""
    end
  end
end
