defmodule Autonomous.Web.ConfigLive do
  @moduledoc """
  US6 — Configuration (`/config`): per-phase model routing and PR
  base/remote, applying forward-only to the live run
  (`specs/008-control-plane/tasks.md` T068-T070). 019: every run is a
  stacked sequential run — there is no concurrency or PR-workflow toggle
  left to configure. 031: also shows, read-only, the repository this instance
  serves and its node name (real identifiers, not editable settings).

  Renders `Config.*`; submits through
  `LiveConfig.apply/1`. On success it broadcasts a `:reconciled` message on
  `ConsoleProjection.topic()` (the same shape the projection's own reconcile
  tick sends) so the status bar and every other mounted LiveView pick up
  the change immediately rather than waiting up to 2s (FR-030), and toasts the
  change (FR-005).

  033 US5: the form tracks `edited` against `applied` (`ConfigDiff`), shows an
  unsaved count with sticky Apply/Reset, and echoes the actual
  `LiveConfig.apply/1` call on success. 039: no budget — cost is
  informational, so there is nothing to configure.
  """

  use Autonomous.Web, :live_view

  alias Autonomous.Web.{
    ConfigDiff,
    ContainerEngineView,
    DeclaredEnvironmentView,
    RunDefaultsView,
    VolumesView
  }

  alias Autonomous.{
    AppliedVolumes,
    Config,
    ConsoleProjection,
    ContainerEngine,
    CredentialMask,
    DeclaredEnvironment,
    HarnessCatalog,
    HarnessRoute,
    LiveConfig,
    Pipeline,
    SettingSource,
    VolumeUsage
  }

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Configuration", current_path: "/config", errors: %{})
     |> refresh()
     |> load_declared_environment()
     |> load_run_defaults()
     |> load_volumes()}
  end

  # 054: the declared environment is fixed at VM boot; read once per mount and never
  # refreshed by `refresh/1`, PubSub or async work.
  defp load_declared_environment(socket) do
    assign(socket,
      declared_environment:
        DeclaredEnvironmentView.state(DeclaredEnvironment.current(), CredentialMask.pairs())
    )
  end

  # 059: the run defaults are applied once at boot (Autonomous.RunDefaults.boot!/0), so the group
  # is read once per mount and never refreshed.
  defp load_run_defaults(socket), do: assign(socket, run_defaults: RunDefaultsView.rows())

  # 041: the applied volume set is fixed at start, so it is read once per mount;
  # a reload re-measures. Sizes are measured off the render path.
  defp load_volumes(socket) do
    applied = AppliedVolumes.current()

    socket = assign(socket, volumes_applied: applied, volume_usage: %{})

    with true <- connected?(socket), {:ok, volumes, _declaration} <- applied do
      Enum.reduce(volumes, socket, fn volume, acc ->
        start_async(acc, {:volume_usage, volume.name}, fn -> VolumeUsage.measure(volume.path) end)
      end)
    else
      _ -> socket
    end
  end

  @impl true
  # 046: the engine probe is a fresh answer for this mount, never a cached one.
  def handle_async(:container_engine, {:ok, result}, socket) do
    {:noreply, assign(socket, container_engine: ContainerEngineView.from_probe(result))}
  end

  def handle_async(:container_engine, {:exit, _reason}, socket) do
    {:noreply, assign(socket, container_engine: ContainerEngineView.crashed())}
  end

  def handle_async({:volume_usage, name}, {:ok, usage}, socket) do
    {:noreply, update(socket, :volume_usage, &Map.put(&1, name, usage))}
  end

  def handle_async({:volume_usage, name}, {:exit, _reason}, socket) do
    usage = {:unknown, "du failed: measurement crashed"}
    {:noreply, update(socket, :volume_usage, &Map.put(&1, name, usage))}
  end

  # Re-reads the applied configuration; the form starts (and, after a
  # successful apply or Reset, returns) clean — `edited == applied`.
  defp refresh(socket) do
    applied = applied_fields()

    socket
    |> assign(
      applied: applied,
      served_repo: Path.expand(Config.repo()),
      instance_node: Atom.to_string(node()),
      model_sources: RunDefaultsView.model_sources(model_phases()),
      harness_routes: harness_routes(),
      harness_sources: RunDefaultsView.harness_sources(HarnessRoute.routable_keys())
    )
    |> put_edited(applied)
    |> load_container_engine()
  end

  # 046: only an instance started with the engine sidecar (`image.capabilities.docker`) shows the row and probes; otherwise
  # no async work starts and the page is unchanged.
  defp load_container_engine(socket) do
    state = ContainerEngineView.state(ContainerEngine.requested?())
    socket = assign(socket, container_engine: state)

    if state == :checking and connected?(socket) do
      start_async(socket, :container_engine, fn -> ContainerEngine.probe([]) end)
    else
      socket
    end
  end

  # 066: the harness each routable key runs on for a run started now (file routes, else the
  # built-in default), as `%{key => %HarnessDescription{}}`.
  defp route_context,
    do: %{harness_default: Config.harness_default(), harness_routes: Config.harness_routes()}

  defp harness_routes do
    ctx = route_context()

    Map.new(HarnessRoute.routable_keys(), fn key ->
      {key, HarnessCatalog.fetch!(HarnessRoute.resolve(key, ctx))}
    end)
  end

  # Every phase with a model choice: the spec-driven loop, then the bugfix loop (070).
  defp model_phases, do: Pipeline.phases() ++ Pipeline.phases(:bugfix)

  defp applied_fields do
    ctx = route_context()

    models =
      Map.new(model_phases(), fn phase ->
        {"model_#{phase}", HarnessRoute.model_for(phase, ctx)}
      end)

    Map.merge(models, %{
      "pr_base" => Config.pr_base(),
      "pr_remote" => Config.pr_remote()
    })
  end

  defp put_edited(socket, edited) do
    changes = ConfigDiff.diff(socket.assigns.applied, edited)
    assign(socket, edited: edited, changes: changes, dirty: ConfigDiff.dirty?(changes))
  end

  # ---- edit / reset / apply ---------------------------------------------

  @impl true
  def handle_event("edit", params, socket) do
    {:noreply, put_edited(socket, edited_from(params, socket.assigns.edited))}
  end

  def handle_event("reset", _params, socket) do
    {:noreply, socket |> assign(errors: %{}) |> put_edited(socket.assigns.applied)}
  end

  def handle_event("apply", params, socket) do
    edited = edited_from(params, socket.assigns.edited)
    socket = put_edited(socket, edited)
    changes = socket.assigns.changes

    case LiveConfig.apply(build_change(edited)) do
      {:ok, _change} ->
        broadcast_reconcile()
        lines = ["Configuration applied" | ConfigDiff.apply_echo(changes, active_run_id())]

        {:noreply,
         socket
         |> assign(errors: %{})
         |> put_flash(:info, Enum.join(lines, "\n"))
         |> refresh()}

      {:error, errors} ->
        {:noreply, assign(socket, errors: errors)}
    end
  end

  defp edited_from(params, prior) do
    Map.new(prior, fn {field, old} -> {field, params[field] || old} end)
  end

  defp build_change(edited) do
    %{
      models: Map.new(model_phases(), fn phase -> {phase, edited["model_#{phase}"]} end),
      pr_base: edited["pr_base"] || "",
      pr_remote: edited["pr_remote"] || ""
    }
  end

  # Mirrors ConsoleProjection's own :reconcile tick so an applied config
  # change is reflected everywhere within the same render cycle instead of
  # waiting up to the 2s tick (FR-030, SC-005).
  defp broadcast_reconcile do
    Phoenix.PubSub.broadcast(
      Autonomous.PubSub,
      ConsoleProjection.topic(),
      {:console, :reconciled,
       %{
         coordinator: coordinator_status(),
         delayed?: false
       }}
    )
  end

  defp coordinator_status, do: ConsoleProjection.coordinator_or_last_known()

  # Same notion of "a run is in flight" as Trigger Run's confirmation.
  defp active_run_id do
    live? = match?(%{finished?: false}, coordinator_status())
    if live? or Autonomous.workers() != [], do: Autonomous.current_run_id()
  end

  # ---- render -----------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <div class="view-config" data-view="config">
      <form
        id="config-form"
        phx-submit="apply"
        phx-change="edit"
        data-form="config"
        data-dirty={@dirty && "true"}
      >
        <fieldset class="config-models form-panel">
          <legend class="sr-only">Per-phase routing</legend>
          <div class="config-toggle-title config-section-title">Per-phase routing</div>
          <p class="config-toggle-sub">
            harness and model each phase runs on; model edits apply to the next phase started
          </p>
          <div class="model-row model-row-head" aria-hidden="true">
            <span></span>
            <span>phase</span>
            <span>harness</span>
            <span>model</span>
          </div>
          <.phase_row
            :for={{phase, idx} <- Enum.with_index(Pipeline.phases(), 1)}
            phase={phase}
            index={idx}
            harness={@harness_routes[phase]}
            harness_source={@harness_sources[phase]}
            model_source={@model_sources[phase]}
            edited={@edited}
          />
          <div data-bugfix-models>
            <div class="config-subsection-title">bugfix phases</div>
            <.phase_row
              :for={{phase, idx} <- Enum.with_index(Pipeline.phases(:bugfix), 1)}
              phase={phase}
              index={idx}
              harness={@harness_routes[phase]}
              harness_source={@harness_sources[phase]}
              model_source={@model_sources[phase]}
              edited={@edited}
            />
          </div>
          <div class="config-subsection-title">other sessions</div>
          <div
            :for={key <- HarnessRoute.routable_keys() -- model_phases()}
            class="model-row"
          >
            <span class="model-row-index"></span>
            <span class="model-row-phase">{key}</span>
            <.harness_cell key={key} harness={@harness_routes[key]} source={@harness_sources[key]} />
            <span></span>
          </div>
          <.form_refusal :if={@errors[:models]} label="Models refused" data-error="models">
            {@errors[:models]}
          </.form_refusal>
        </fieldset>

        <fieldset class="config-pr form-panel">
          <legend class="sr-only">PR workflow</legend>
          <div class="config-toggle-title config-section-title">Stacked PR workflow</div>
          <p class="config-toggle-sub">
            every run — one feature at a time, one PR per feature, stacked bottom-up
          </p>
          <div class="config-pr-fields">
            <label>
              PR_BASE
              <input type="text" name="pr_base" value={@edited["pr_base"]} class="console-input" />
              <.form_refusal :if={@errors[:pr_base]} label="PR_BASE refused" data-error="pr_base">
                {@errors[:pr_base]}
              </.form_refusal>
            </label>
            <label>
              PR_REMOTE
              <input
                type="text"
                name="pr_remote"
                value={@edited["pr_remote"]}
                class="console-input"
              />
              <.form_refusal
                :if={@errors[:pr_remote]}
                label="PR_REMOTE refused"
                data-error="pr_remote"
              >
                {@errors[:pr_remote]}
              </.form_refusal>
            </label>
          </div>
        </fieldset>

        <div class="config-section-divider" role="separator">
          <span>fixed at container start — read only</span>
        </div>

        <fieldset class="form-panel" data-instance>
          <legend class="sr-only">Instance</legend>
          <div class="config-toggle-title config-section-title">instance</div>
          <dl class="config-fields">
            <dt>served repository</dt>
            <dd class="config-instance-id" data-instance-repo>{@served_repo}</dd>
            <dt>instance node</dt>
            <dd class="config-instance-id" data-instance-node>{@instance_node}</dd>
            <dt :if={@container_engine != :hidden}>container engine</dt>
            <dd
              :if={@container_engine != :hidden}
              class="config-instance-id"
              data-container-engine
            >
              {ContainerEngineView.summary(@container_engine)}
            </dd>
          </dl>
        </fieldset>

        <.declared_environment_group state={@declared_environment} />

        <.run_defaults_group rows={@run_defaults} />

        <.volumes_group state={VolumesView.state(@volumes_applied, @volume_usage)} />

        <div class="config-actionbar" data-actionbar>
          <span :if={@dirty} class="config-unsaved" data-unsaved>{map_size(@changes)} unsaved</span>
          <button
            type="button"
            class="btn-secondary"
            phx-click="reset"
            disabled={not @dirty}
            data-action="reset-config"
          >
            Reset
          </button>
          <button type="submit" class="btn-primary" data-action="apply-config">Apply</button>
        </div>
      </form>
    </div>
    """
  end

  # ---- routing table cells ---------------------------------------------------

  attr(:phase, :atom, required: true)
  attr(:index, :integer, required: true)
  attr(:harness, :any, required: true)
  attr(:harness_source, :atom, required: true)
  attr(:model_source, :atom, required: true)
  attr(:edited, :map, required: true)

  # One phase: its position in its workflow, the harness it routes to and its model choice.
  defp phase_row(assigns) do
    ~H"""
    <div class="model-row">
      <span class="model-row-index">{pad_ordinal(@index)}</span>
      <span class="model-row-phase">{@phase}</span>
      <.harness_cell key={@phase} harness={@harness} source={@harness_source} />
      <div class="model-row-model">
        <.model_choice phase={@phase} harness={@harness} edited={@edited} />
        <span
          class="run-context-chip"
          data-model-source={@phase}
          data-source={Atom.to_string(@model_source)}
        >{SettingSource.label(@model_source)}</span>
      </div>
    </div>
    """
  end

  attr(:key, :atom, required: true)
  attr(:harness, :any, required: true)
  attr(:source, :atom, required: true)

  # 066: the harness a routable key runs on, with where that choice came from.
  defp harness_cell(assigns) do
    ~H"""
    <span class="model-row-harness" data-harness-route={@key} data-harness={@harness.name}>
      <span class="model-row-harness-label">{@harness.label}</span>
      <span class="run-context-chip" data-source={Atom.to_string(@source)}>{SettingSource.label(@source)}</span>
    </span>
    """
  end

  attr(:phase, :atom, required: true)
  attr(:harness, :any, required: true)
  attr(:edited, :map, required: true)

  # Free text when the routed harness lists no accepted models, else one button-style radio per model.
  defp model_choice(%{harness: %{models: %{accepted: []}}} = assigns) do
    ~H"""
    <div class="model-row-options">
      <input
        type="text"
        name={"model_#{@phase}"}
        value={@edited["model_#{@phase}"]}
        class="console-input"
        data-model-free-text={@phase}
      />
    </div>
    """
  end

  defp model_choice(assigns) do
    ~H"""
    <div class="model-row-options">
      <label
        :for={model <- @harness.models.accepted}
        class={["model-option", @edited["model_#{@phase}"] == model && "model-option-active"]}
      >
        <input
          type="radio"
          name={"model_#{@phase}"}
          value={model}
          checked={@edited["model_#{@phase}"] == model}
          class="model-option-input"
        /> {model}
      </label>
    </div>
    """
  end

  # ---- 059: run defaults group ---------------------------------------------

  attr(:rows, :list, required: true)

  defp run_defaults_group(assigns) do
    ~H"""
    <fieldset class="form-panel" data-run-defaults>
      <legend class="sr-only">Run defaults</legend>
      <div class="config-toggle-title config-section-title">run defaults</div>
      <p class="config-toggle-sub" data-run-defaults-note>
        values from the target's <span class="config-instance-id">.autonomous.toml</span>
        at container start; edits apply after restart
      </p>
      <dl class="config-fields">
        <%= for row <- @rows do %>
          <dt class="config-instance-id">{row.key}</dt>
          <dd class="config-instance-id" data-run-default={row.key} data-source={row.source}>
            <span>{row.value}</span>
            <span class="run-context-chip" data-source-label>{SettingSource.label(row.source)}</span>
          </dd>
        <% end %>
      </dl>
    </fieldset>
    """
  end

  # ---- 054: declared environment group ------------------------------------

  attr(:state, :any, required: true)

  defp declared_environment_group(%{state: {:unavailable, reason}} = assigns) do
    assigns = assign(assigns, reason: reason)

    ~H"""
    <fieldset class="form-panel" data-declared-env="unavailable">
      <legend class="sr-only">Declared environment</legend>
      <div class="config-toggle-title config-section-title">declared environment</div>
      <p class="config-toggle-sub" data-declared-env-unavailable>
        declared environment unavailable: <span class="config-instance-id">{@reason}</span>
      </p>
    </fieldset>
    """
  end

  defp declared_environment_group(%{state: {:rows, rows}} = assigns) do
    assigns = assign(assigns, rows: rows)

    ~H"""
    <fieldset class="form-panel" data-declared-env="available">
      <legend class="sr-only">Declared environment</legend>
      <div class="config-toggle-title config-section-title">declared environment</div>
      <p class="config-toggle-sub">
        as built at start — edits to <span class="config-instance-id">.autonomous.toml</span>
        since then are not shown
      </p>
      <dl class="config-fields">
        <dt>image</dt>
        <dd class="config-instance-id" data-declared-env-tag>{@rows.tag}</dd>
        <dt>system packages</dt>
        <dd data-declared-env-packages>
          <div :for={package <- @rows.packages} class="config-instance-id">{package}</div>
          <span :if={@rows.packages == []}>no packages declared</span>
        </dd>
        <dt>setup steps</dt>
        <dd class="config-instance-id" data-declared-env-setup>{@rows.setup_count}</dd>
        <dt>capabilities</dt>
        <dd data-declared-env-capabilities data-declared-env-capabilities-none={@rows.capabilities == []}>
          <div
            :for={cap <- @rows.capabilities}
            data-declared-env-capability={cap.name}
          >
            <span class="config-instance-id">{cap.name}</span>
            <%= if cap.detail do %>
              {" playwright "}<span class="config-instance-id">{String.replace_prefix(cap.detail, "playwright ", "")}</span>
            <% end %>
          </div>
          <span :if={@rows.capabilities == []}>no capabilities declared</span>
        </dd>
        <dt>registries</dt>
        <dd data-declared-env-registries data-declared-env-registries-none={@rows.registries == []}>
          <div :for={r <- @rows.registries} data-declared-env-registry={r.name}>
            <span class="config-instance-id">{r.name}</span>
            {" "}<span class="config-instance-id">{r.ecosystem}</span>
            {" "}{r.url}
          </div>
          <span :if={@rows.registries == []}>no registries declared</span>
        </dd>
        <dt :if={@rows.managers == []}>managers</dt>
        <dd :if={@rows.managers == []} data-declared-env-managers-none>no managers declared</dd>
      </dl>
      <table :if={@rows.managers != []} class="backlog-table">
        <thead>
          <tr>
            <th>manager</th>
            <th>files</th>
            <th>path dirs</th>
            <th>variables</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={manager <- @rows.managers} data-declared-env-manager={manager.name}>
            <td class="config-instance-id">{manager.name}</td>
            <%= if manager.nothing_declared? do %>
              <td colspan="3">no files, path or variables declared</td>
            <% else %>
              <td class="config-instance-id">
                <div :for={file <- manager.files}>{file}</div>
              </td>
              <td class="config-instance-id">
                <div :for={dir <- manager.path}>{dir}</div>
              </td>
              <td class="config-instance-id">
                <div :for={label <- manager.env_labels}>{label}</div>
              </td>
            <% end %>
          </tr>
        </tbody>
      </table>
    </fieldset>
    """
  end

  # ---- 041: declared volumes group ----------------------------------------

  attr(:state, :any, required: true)

  defp volumes_group(%{state: :hidden} = assigns), do: ~H""

  defp volumes_group(%{state: {:refused, _reason}} = assigns) do
    ~H"""
    <fieldset class="config-volumes form-panel" data-volumes>
      <legend class="sr-only">Declared volumes</legend>
      <.form_refusal label="AUTONOMOUS_VOLUMES unreadable" data-error="volumes">
        {elem(@state, 1)}
      </.form_refusal>
    </fieldset>
    """
  end

  defp volumes_group(%{state: {:rows, declaration, rows}} = assigns) do
    assigns = assign(assigns, declaration: declaration, rows: rows)

    ~H"""
    <fieldset class="config-volumes form-panel" data-volumes>
      <legend class="sr-only">Declared volumes</legend>
      <div class="config-toggle-title config-section-title">declared volumes</div>
      <p class="config-toggle-sub">
        as applied at start — edits to <span class="config-instance-id">.autonomous.toml</span>
        since then are not shown
      </p>
      <p :if={@declaration} class="config-toggle-sub config-instance-id" data-volumes-declaration>
        {@declaration}
      </p>
      <table class="backlog-table">
        <thead>
          <tr>
            <th>name</th>
            <th>mount path</th>
            <th>variables</th>
            <th>path dirs</th>
            <th>space used</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @rows} data-volume={row.name}>
            <td class="config-instance-id">{row.name}</td>
            <td class="config-instance-id">{row.path}</td>
            <td class="config-instance-id">
              <div :for={label <- VolumesView.env_labels(row.env)}>{label}</div>
            </td>
            <td class="config-instance-id">
              <div :for={dir <- row.path_dirs}>{dir}</div>
            </td>
            <td data-volume-usage={VolumesView.usage_state(row.usage)}>
              {VolumesView.usage_text(row.usage)}
            </td>
          </tr>
        </tbody>
      </table>
    </fieldset>
    """
  end
end
