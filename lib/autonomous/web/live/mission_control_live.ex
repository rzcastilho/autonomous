defmodule Autonomous.Web.MissionControlLive do
  @moduledoc """
  US1 — Mission Control (`/`), the MVP slice
  (`specs/008-control-plane/tasks.md` T023-T030): status-count strip, backlog
  table (id, slug, status, seven-phase progress, elapsed, spend), cost gauge
  (rendered by the shared status bar — `Autonomous.Web.Layouts`), and
  a bounded live telemetry feed, all updating without reload. Clicking a row
  opens the feature drawer.

  Seeds from `ConsoleReadModel.merge/3` on mount, then updates from
  `ConsoleProjection`'s PubSub broadcasts (`{:console, :feature_updated | :feed
  | :reconciled | :run_finished, ...}`) — no message carries authority on its
  own; `:reconciled` supersedes drift (FR-033/SC-005).

  Test seam: `Application.get_env(:autonomous, :console_test_runner)`,
  mirroring `TriggerLive`/`EscalationsLive`, is injected as the `:runner` opt
  on the continue action so LiveView tests never touch a real worktree/CLI.
  """

  use Autonomous.Web, :live_view

  # Bounded wait on the run controller (feature 038); past it the action reports
  # "unreachable" instead of crashing the view.
  @run_wait_ms 5_000

  alias Phoenix.LiveView.JS

  alias Autonomous.{
    ConsoleHydration,
    ConsoleProjection,
    ConsoleReadModel,
    BugfixOutcome,
    DeadlineOutcome,
    PublishOutcome
  }

  @status_order [
    :pending,
    :blocked,
    :running,
    :awaiting_answers,
    :escalated,
    :halted,
    :failed,
    :done
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(Autonomous.PubSub, ConsoleProjection.topic())
    end

    {:ok,
     socket
     |> assign(
       page_title: "Mission Control",
       current_path: "/",
       selected_feature_id: nil,
       telemetry_hidden?: false
     )
     |> seed()
     |> refresh_run_state()}
  end

  defp seed(socket) do
    view =
      ConsoleReadModel.merge(coordinator_status(), ConsoleProjection.read_safe())

    delayed? = ConsoleProjection.last_known().delayed?
    assign(socket, view: view |> overlay_manifest() |> Map.put(:delayed?, delayed?))
  end

  # 019 (contracts/parked-run.md § 6): the parked banner is sourced from the
  # store directly, not from the live Coordinator snapshot — it must render
  # correctly whether the Coordinator that parked the run is still alive
  # (`view.active?`) or this is a cold boot with none at all. Checked first
  # because `current_run_detail/0` (below) only ever finds an `:in_flight`
  # run — a `:parked` one would otherwise never be seen here.
  defp refresh_run_state(socket) do
    assign(socket, run_state: current_run_state())
  end

  defp current_run_state do
    repo_id = Autonomous.RepoIdentity.partition(Autonomous.Config.repo())

    case Autonomous.Store.parked_run(repo_id) do
      {:ok, summary} -> ConsoleReadModel.run_state(%{run: summary})
      :none -> ConsoleReadModel.run_state(current_run_detail())
    end
  end

  # No live Coordinator (fresh boot, no resume yet) — fall back to the store's
  # current in-flight run (018, contracts/console-runs.md) so Mission Control
  # shows last-known per-feature state instead of the blank "no active run"
  # empty state, including each feature's phase timeline, so the operator can
  # see what actually ran before the crash, not just the terminal status.
  defp overlay_manifest(view) do
    ConsoleReadModel.hydrate(view, current_run_detail(), DateTime.utc_now())
  end

  defp current_run_detail do
    case Autonomous.current_run_id() do
      nil ->
        nil

      run_id ->
        case Autonomous.run_detail(run_id) do
          {:ok, detail} -> detail
          _ -> nil
        end
    end
  end

  defp coordinator_status, do: ConsoleProjection.coordinator_or_last_known()

  # ---- live updates (FR-010, FR-033/SC-005) --------------------------------

  @impl true
  def handle_info({:console, :feature_updated, %{id: id, feature: feature}}, socket) do
    view = socket.assigns.view

    merged =
      ConsoleHydration.apply_update(Map.get(view.per_feature, id), feature, DateTime.utc_now())

    {:noreply, assign(socket, view: %{view | per_feature: Map.put(view.per_feature, id, merged)})}
  end

  def handle_info({:console, event, _payload}, socket)
      when event in [:conversation_opened, :conversation_closed] do
    # 045: the row no longer shows a live-session link; the embedded panel follows sessions itself.
    {:noreply, socket}
  end

  def handle_info({:console, :feed, entry}, socket) do
    view = socket.assigns.view
    {:noreply, assign(socket, view: %{view | feed: Enum.take([entry | view.feed], 200)})}
  end

  def handle_info(
        {:console, :reconciled, %{coordinator: coordinator_status} = payload},
        socket
      ) do
    view = ConsoleReadModel.merge(coordinator_status, ConsoleProjection.read_safe())

    view = view |> overlay_manifest() |> Map.put(:delayed?, Map.get(payload, :delayed?, false))
    {:noreply, socket |> assign(view: view) |> refresh_run_state()}
  end

  def handle_info({:console, :run_finished, report}, socket) do
    view = socket.assigns.view
    # A finish that parked the run already wrote `state: :parked` to the
    # store synchronously before this broadcast fired (Coordinator.finish_run/1
    # parks-or-closes before notifying its owner) — safe to re-read here.
    {:noreply,
     socket
     |> assign(view: %{view | finished?: true, report: report})
     |> refresh_run_state()}
  end

  # ---- parked-run actions (019, contracts/parked-run.md § 3-5) --------------

  @impl true
  def handle_event("continue_run", _params, socket) do
    case run_unlinked(fn -> Autonomous.continue_run(test_opts()) end) do
      {:error, :controller_unreachable} ->
        {:noreply, put_flash(socket, :error, "Could not reach the run controller; try again")}

      {:error, {:controller_unreachable, _reason}} ->
        {:noreply, put_flash(socket, :error, "Could not reach the run controller; try again")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Continue failed: #{inspect(reason)}")}

      _on_start ->
        {:noreply, socket |> put_flash(:info, "Run continuing") |> refresh_run_state()}
    end
  end

  def handle_event("end_run", _params, socket) do
    case Autonomous.end_run() do
      {:ok, _run} ->
        {:noreply, socket |> put_flash(:info, "Run ended") |> refresh_run_state()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "End failed: #{inspect(reason)}")}
    end
  end

  # ---- drawer ---------------------------------------------------------------

  @impl true
  def handle_event("select_feature", %{"id" => id}, socket) do
    {:noreply, assign(socket, selected_feature_id: id)}
  end

  def handle_event("close_drawer", _params, socket) do
    {:noreply, assign(socket, selected_feature_id: nil)}
  end

  # ---- telemetry feed visibility (045) --------------------------------------
  # The feed keeps accumulating in `view.feed` while hidden, so showing it again
  # restores everything received meanwhile. The choice is remembered per browser
  # by the `TelemetryPref` hook (`telemetry_pref` push / `telemetry_restore`).

  def handle_event("telemetry_hide", _params, socket) do
    {:noreply,
     socket
     |> assign(telemetry_hidden?: true)
     |> push_event("telemetry_pref", %{hidden: true})}
  end

  def handle_event("telemetry_show", _params, socket) do
    {:noreply,
     socket
     |> assign(telemetry_hidden?: false)
     |> push_event("telemetry_pref", %{hidden: false})}
  end

  def handle_event("telemetry_restore", %{"hidden" => true}, socket) do
    {:noreply, assign(socket, telemetry_hidden?: true)}
  end

  def handle_event("telemetry_restore", _params, socket), do: {:noreply, socket}

  # ---- render -----------------------------------------------------------

  @impl true
  def render(assigns) do
    assigns =
      assigns
      |> assign(:status_counts, status_counts(assigns.view))
      |> assign(:recovered?, not assigns.view.active? and assigns.view.per_feature != %{})
      |> assign(:awaiting_by_feature, awaiting_by_feature())

    ~H"""
    <div class="view-mission-control" data-view="mission-control">
      <div :if={@run_state.state == :parked} class="parked-banner" data-state="parked">
        <p class="parked-banner-message">
          Run parked at <strong class="parked-banner-mono">{@run_state.stopped_by}</strong>
          — <span class="parked-banner-mono">{describe_reason(@run_state.stopped_reason)}</span>
        </p>
        <p class="parked-banner-actions">
          <button type="button" phx-click="continue_run" class="btn-primary" data-action="continue-run">
            continue_run/1
          </button>
          <span class="parked-banner-hint">resumes the parked run from where it stopped</span>
          <button type="button" phx-click="end_run" class="btn-secondary" data-action="end-run">
            end_run/1
          </button>
          <span class="parked-banner-hint">closes the run out as ended by the operator</span>
        </p>
      </div>

      <div :if={not @view.active? and not @recovered?} class="empty-state" data-state="no-active-run">
        <p>No active run.</p>
        <p>Start one from <a href="/trigger">Trigger Run</a>.</p>
      </div>

      <div :if={@recovered?} class="recovered-banner" data-state="recovered-run">
        <p>Showing last known state from before a restart — not live.</p>
        <p>
          Resume it from <code>iex</code>: <code>Autonomous.resume_run/1</code>,
          or start a new one from <a href="/trigger">Trigger Run</a>.
        </p>
      </div>

      <div :if={@view.active? and @view.finished?} class="run-finished" data-state="finished">
        <h2>Run complete</h2>
        <dl class="run-report">
          <dt>Done</dt>
          <dd>{length(@view.report[:done] || [])}</dd>
          <dt>Escalated</dt>
          <dd>{length(@view.report[:escalated] || [])}</dd>
          <dt>Halted</dt>
          <dd>{length(@view.report[:halted] || [])}</dd>
          <dt>Failed</dt>
          <dd>{length(@view.report[:failed] || [])}</dd>
          <dt>Blocked</dt>
          <dd>{length(@view.report[:blocked] || [])}</dd>
          <dt>Spend</dt>
          <dd>${format_money(@view.report[:spend])}</dd>
        </dl>
      </div>

      <div
        :if={(@view.active? or @recovered?) and not @view.finished?}
        id="mission-live"
        class="run-live"
        data-state="live"
        phx-hook="TelemetryPref"
      >
        <div class="mission-grid" data-telemetry={if @telemetry_hidden?, do: "hidden", else: "shown"}>
          <div class="mission-main">
            <p
              :if={@telemetry_hidden? and Map.get(@view, :delayed?, false)}
              class="recovered-banner"
              data-console-delayed
            >
              live status delayed — <span class="parked-banner-mono">Coordinator.status/1</span>
              not answering; showing last known state
            </p>
            <div class="mission-main-head">
              <div class="status-count-strip" data-status-strip>
                <div
                  :for={{status, count} <- @status_counts}
                  class="status-count-cell"
                  data-status={status}
                  data-zero={count == 0}
                >
                  <span class="status-dot" data-status={status}></span>
                  <span class="status-name">{status}</span>
                  <span class="count">{count}</span>
                </div>
              </div>
              <button
                :if={@telemetry_hidden?}
                type="button"
                class="btn-secondary btn-compact"
                phx-click="telemetry_show"
                aria-expanded="false"
                aria-controls="mission-feed"
                data-telemetry-toggle="show"
              >
                show telemetry
              </button>
            </div>

            <div class="backlog-scroll">
            <table class="backlog-table">
              <thead>
                <tr>
                  <th>ID</th>
                  <th>Slug</th>
                  <th>Status</th>
                  <th>Progress</th>
                  <th>Elapsed</th>
                  <th>Spend</th>
                </tr>
              </thead>
              <tbody>
                <tr
                  :for={{id, f} <- Enum.sort_by(@view.per_feature, fn {id, _} -> id end)}
                  phx-click={
                    if f.status == :awaiting_answers,
                      do: JS.navigate("/escalations#awaiting-#{id}"),
                      else: "select_feature"
                  }
                  phx-value-id={id}
                  data-feature-row={id}
                >
                  <td>{id}</td>
                  <td class="cell-secondary">
                    <span class="cell-truncate" title={f.slug}>{f.slug}</span>
                  </td>
                  <td class="cell-status">
                    <.status_pill status={f.status} />
                    <span
                      :if={awaiting_meta(Map.get(@awaiting_by_feature, id))}
                      class="awaiting-meta"
                    >
                      {awaiting_meta(Map.get(@awaiting_by_feature, id))}
                    </span>
                  </td>
                  <td class="cell-progress">
                    <.phase_strip
                      phases={f.phases}
                      status={f.status}
                      chunk={f[:chunk]}
                      remediation={f[:remediation]}
                      workflow={f[:workflow] || :sdd}
                      attempt={f[:bugfix_attempt]}
                      attempt_limit={f[:bugfix_max_attempts]}
                    />
                    <.phase_position_label
                      phases={f.phases}
                      workflow={f[:workflow] || :sdd}
                      attempt={f[:bugfix_attempt]}
                      attempt_limit={f[:bugfix_max_attempts]}
                      outcomes={f[:bugfix_outcomes]}
                    />
                  </td>
                  <td class="cell-secondary">{format_elapsed(f.elapsed_ms)}</td>
                  <td class="cell-spend">${format_money(f.spend)}</td>
                </tr>
              </tbody>
            </table>
            </div>

            <section class="mc-live-panel" data-live-panel aria-label="Live session">
              {live_render(@socket, Autonomous.Web.ConversationPanelLive,
                id: "mc-conversation"
              )}
            </section>
          </div>

          <div :if={not @telemetry_hidden?} id="mission-feed" class="mission-feed">
            <div class="mission-feed-header">
              Telemetry
              <button
                type="button"
                class="btn-link mission-feed-toggle"
                phx-click="telemetry_hide"
                aria-expanded="true"
                aria-controls="mission-feed"
                data-telemetry-toggle="hide"
              >
                hide
              </button>
            </div>
            <p :if={Map.get(@view, :delayed?, false)} class="recovered-banner" data-console-delayed>
              live status delayed — <span class="parked-banner-mono">Coordinator.status/1</span>
              not answering; showing last known state
            </p>
            <ul class="telemetry-feed">
              <li
                :for={entry <- @view.feed}
                class={"feed-entry feed-#{entry.severity}"}
                data-feature-id={entry.feature_id}
              >
                <span class="feed-time">{Calendar.strftime(entry.at, "%H:%M:%S")}</span>
                <span class="status-dot" data-status={feed_status(@view, entry)}></span>
                <span class="feed-id">{entry.feature_id}</span>
                <span class="feed-text">{entry.text}</span>
              </li>
            </ul>
          </div>
        </div>
      </div>

      <.feature_drawer
        :if={@selected_feature_id}
        feature_id={@selected_feature_id}
        feature={Map.get(@view.per_feature, @selected_feature_id)}
        on_close="close_drawer"
      />
    </div>
    """
  end

  defp awaiting_by_feature do
    Map.new(Autonomous.pending_questions(), &{&1.feature_id, &1})
  end

  defp feed_status(view, entry) do
    case Map.get(view.per_feature, entry.feature_id) do
      %{status: status} -> status_class(status)
      _ -> "pending"
    end
  end

  defp status_counts(view) do
    frequencies = view.per_feature |> Map.values() |> Enum.frequencies_by(& &1.status)
    Enum.map(@status_order, &{&1, Map.get(frequencies, &1, 0)})
  end

  # `continue_run/1` defaults the Coordinator's `:owner` to its caller, and the
  # final `{:run_complete, report}` goes to that owner. Called from this view's
  # own process, the report landed here — a message this view has no clause
  # for — and crashed it when the continued run drained. An unlinked task is
  # the owner instead: it exits as soon as the call returns, so the report is
  # simply dropped; this view learns of the finish via `:run_finished`.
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

  defp test_opts do
    case Application.get_env(:autonomous, :console_test_runner) do
      nil -> []
      runner -> [runner: runner]
    end
  end

  defp describe_reason(reason),
    do:
      PublishOutcome.describe(reason) || BugfixOutcome.describe(reason) ||
        DeadlineOutcome.describe(reason) || inspect(reason)
end
