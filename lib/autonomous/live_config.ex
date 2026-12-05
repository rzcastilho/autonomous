defmodule Autonomous.LiveConfig do
  @moduledoc """
  Forward-only apply of a Config view edit to the **current live run**
  (`specs/008-control-plane/contracts/live_config.md`). Satisfies FR-029..FR-032
  and FR-037: every accepted edit retunes work not yet started — never
  retroactive, never persisted as a cross-run default.

  Validates all submitted fields before applying any of them (Fail Loud,
  Constitution II) — a single invalid field rejects the whole change with no
  setter call. On success, dispatches each field via the mechanism table:
  per-phase models and PR settings go to app env (`Config.model_for/1` and
  friends are read at call time).
  019: `:pr_workflow`/`:max_concurrency` are retired — every run is a stacked
  sequential run, so there is nothing left to toggle. 039: `:budget_usd` is retired too — cost is informational, so an edit
  naming it is refused (nothing applied), not silently ignored.

  018/FR-027: a successful apply against a live run also records a settings
  amendment through the store — changed keys only, old -> new — so the
  record explains why later work behaved differently from earlier work. A
  no-op with no live `Coordinator` (most unit tests) or no store-backed run.
  """

  alias Autonomous.{
    Config,
    Coordinator,
    HarnessCatalog,
    HarnessDescription,
    HarnessRoute,
    RepoIdentity,
    Store
  }

  alias Autonomous.Store.Writer

  @app :autonomous

  @type change :: %{
          optional(:models) => %{(atom() | String.t()) => String.t()},
          optional(:pr_base) => String.t(),
          optional(:pr_remote) => String.t()
        }

  @doc "Validate then apply every field in `changes`. All-or-nothing: any invalid field applies none."
  @spec apply(change()) :: {:ok, change()} | {:error, %{atom() => String.t()}}
  def apply(changes) when is_map(changes) do
    case validate(changes) do
      :ok ->
        record_amendment(changes)
        Enum.each(changes, &dispatch/1)
        {:ok, changes}

      {:error, _errors} = error ->
        error
    end
  end

  # ---- store amendment (018, FR-027) ---------------------------------------

  defp record_amendment(changes) do
    if Process.whereis(Coordinator) do
      case Store.current_run_key(RepoIdentity.partition(Config.repo())) do
        nil ->
          :ok

        run_key ->
          diff =
            Map.new(changes, fn {field, new} -> {field, %{old: old_value(field), new: new}} end)

          Writer.record_settings_amendment(run_key, diff, DateTime.utc_now())
      end
    end

    :ok
  end

  defp old_value(:models), do: Config.models()
  defp old_value(:pr_base), do: Config.pr_base()
  defp old_value(:pr_remote), do: Config.pr_remote()

  # ---- validation (bounds, Fail Loud) --------------------------------------

  defp validate(changes) do
    errors =
      Enum.reduce(changes, %{}, fn {field, value}, acc ->
        case validate_field(field, value) do
          :ok -> acc
          {:error, message} -> Map.put(acc, field, message)
        end
      end)

    if errors == %{}, do: :ok, else: {:error, errors}
  end

  defp validate_field(:budget_usd, _v),
    do: {:error, "budget_usd is retired (039: cost is informational; runs never stop on spend)"}

  defp validate_field(:models, models) when is_map(models) do
    # 066: a model is valid when the harness the phase routes to accepts it (the live run's
    # routes; the built-in default harness when it has none).
    ctx = %{harness_default: Config.harness_default(), harness_routes: Config.harness_routes()}

    invalid =
      for {phase, model} <- models,
          not HarnessDescription.accepts_model?(
            HarnessCatalog.fetch!(HarnessRoute.resolve(phase, ctx)),
            model
          ),
          do: {phase, model}

    if invalid == [], do: :ok, else: {:error, "invalid model(s): #{inspect(invalid)}"}
  end

  defp validate_field(:pr_base, v) when is_binary(v), do: :ok
  defp validate_field(:pr_base, _v), do: {:error, "must be a string"}

  defp validate_field(:pr_remote, v) when is_binary(v), do: :ok
  defp validate_field(:pr_remote, _v), do: {:error, "must be a string"}

  defp validate_field(field, _value), do: {:error, "unknown field #{inspect(field)}"}

  # ---- dispatch (the apply table) ------------------------------------------

  defp dispatch({:models, models}) do
    ctx = %{harness_default: Config.harness_default(), harness_routes: Config.harness_routes()}

    current =
      Map.new(Config.models(), fn {phase, _} -> {phase, HarnessRoute.model_for(phase, ctx)} end)

    # Only a changed phase becomes an explicit choice (066): a value equal to what the phase
    # already resolves to is not stored, so a default never leaks to another harness.
    {updated, edited} =
      Enum.reduce(models, {Config.explicit_models(), MapSet.new()}, fn {phase, model},
                                                                       {acc, edited} ->
        phase = phase_atom(phase)

        if Map.get(current, phase) == model,
          do: {acc, edited},
          else: {Map.put(acc, phase, model), MapSet.put(edited, phase)}
      end)

    Application.put_env(@app, :models, updated)

    # 059: remember which phases an operator changed, so the Configuration page can label them
    # `live edit` instead of `file`/`default` (SettingSource.config_source/2).
    Application.put_env(
      @app,
      :models_live_edited,
      MapSet.union(Application.get_env(@app, :models_live_edited, MapSet.new()), edited)
    )
  end

  defp dispatch({:pr_base, v}), do: Application.put_env(@app, :pr_base, v)
  defp dispatch({:pr_remote, v}), do: Application.put_env(@app, :pr_remote, v)

  defp phase_atom(phase) when is_atom(phase), do: phase
  defp phase_atom(phase) when is_binary(phase), do: String.to_existing_atom(phase)
end
