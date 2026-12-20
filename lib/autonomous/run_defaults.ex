defmodule Autonomous.RunDefaults do
  @moduledoc """
  The target's run defaults, declared in the `[run]` table of `.autonomous.toml`
  (feature 059, contracts/run-defaults-json.md).

  The host wrapper validates the table (`scripts/target_file.py`) and hands the container one
  `AUTONOMOUS_RUN_DEFAULTS` JSON v1 value; `config/runtime.exs` captures it into
  `:run_defaults_raw`. This module decodes it strictly (every violation collected, nothing
  clamped or dropped) and, at boot, writes each file value into the app-env key the matching
  `Config` accessor already reads — so the existing precedence (run option, recorded value,
  file, default) needs no new branch. Nothing under `lib/` reads TOML (FR-013).

  Pure except `boot!/0`, the single boot-time side effect.
  """

  alias Autonomous.{
    Bugfix,
    Config,
    HarnessCatalog,
    HarnessDescription,
    HarnessRoute,
    InteractiveClarify,
    Remediation,
    Report,
    Severity
  }

  defmodule InvalidError do
    @moduledoc "Boot refusal: the `[run]` snapshot carries a value the orchestrator rejects."
    defexception [:message, violations: []]
  end

  defstruct plan_stack: nil,
            models: %{},
            analyze: %{},
            clarify: %{},
            limits: %{},
            bugfix: %{},
            harness: %{default: nil, routes: %{}}

  @type violation :: {String.t(), term(), String.t() | :unknown_key | :malformed}
  @type t :: %__MODULE__{
          plan_stack: [String.t()] | nil,
          models: %{atom() => String.t()},
          analyze: %{atom() => term()},
          clarify: %{atom() => term()},
          limits: %{atom() => pos_integer()},
          bugfix: %{atom() => non_neg_integer() | boolean()},
          harness: %{default: String.t() | nil, routes: %{String.t() => String.t()}}
        }

  @analyze ~w(auto_remediation auto_remediation_threshold auto_remediation_attempt_limit
              auto_remediation_model auto_remediation_exhaustion_policy)
  @clarify ~w(interactive answer_timeout_s max_rounds)
  @limits ~w(phase_timeout_min implement_chunk_timeout_per_task_min)
  @bugfix ~w(max_attempts max_refixes accept_deferred)

  # 065: a setting the session contract cannot honour is refused by name, not ignored.
  @retired_limits %{
    "implement_max_turns" =>
      "is retired (065): a chunk is bounded by its deadline (run.limits.implement_chunk_timeout_per_task_min)"
  }
  @retired_app_env [implement_max_turns: "run.limits.implement_max_turns"]
  @groups [
    {"analyze", :analyze, @analyze},
    {"clarify", :clarify, @clarify},
    {"limits", :limits, @limits},
    {"bugfix", :bugfix, @bugfix}
  ]

  @phases ~w(specify clarify plan tasks analyze implement converge describe
             assess review fix test)

  # 066: the keys of `[run.harness]` (the routable keys of `HarnessRoute`); `init` is refused.
  @init_refusal "is not routable: init runs before this file exists; use scripts/autonomous init --harness"

  @doc "Every dotted key a `[run]` table may set (`run.models.<phase>` once per routed phase)."
  @spec keys() :: [String.t()]
  def keys do
    ["run.plan_stack"] ++
      Enum.map(@phases, &"run.models.#{&1}") ++
      ["run.harness.default" | Enum.map(HarnessRoute.routable_keys(), &"run.harness.#{&1}")] ++
      Enum.flat_map(@groups, fn {group, _field, names} ->
        Enum.map(names, &"run.#{group}.#{&1}")
      end)
  end

  @doc """
  Decode the snapshot. `nil`/`""` mean it was not set (`{:ok, nil}`). Otherwise `{:ok, t()}`
  or `{:error, [violation]}` carrying every violation found.
  """
  @spec decode(String.t() | nil) :: {:ok, t() | nil} | {:error, [violation()]}
  def decode(nil), do: {:ok, nil}
  def decode(""), do: {:ok, nil}

  def decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{"version" => 1, "run" => %{} = run}} -> decode_run(run)
      _ -> {:error, [{"run", raw, :malformed}]}
    end
  end

  def decode(raw), do: {:error, [{"run", raw, :malformed}]}

  defp decode_run(run) do
    {acc, violations} =
      Enum.reduce(run, {%__MODULE__{}, []}, fn
        {"plan_stack", value}, {acc, vs} ->
          case plan_stack(value) do
            :ok -> {%{acc | plan_stack: value}, vs}
            {:error, reason} -> {acc, [{"run.plan_stack", value, reason} | vs]}
          end

        {"models", %{} = models}, {acc, vs} ->
          Enum.reduce(models, {acc, vs}, &model/2)

        {"harness", %{} = table}, {acc, vs} ->
          Enum.reduce(table, {acc, vs}, &harness/2)

        {group, %{} = table}, {acc, vs} when group in ~w(analyze clarify limits bugfix) ->
          {_g, field, names} = List.keyfind(@groups, group, 0)
          Enum.reduce(table, {acc, vs}, &group_entry(group, field, names, &1, &2))

        {key, value}, {acc, vs} ->
          reason =
            if key in ~w(models analyze clarify limits bugfix harness),
              do: :malformed,
              else: :unknown_key

          {acc, [{"run.#{key}", value, reason} | vs]}
      end)

    {acc, violations} = validate_routed_models(acc, violations)

    case violations do
      [] -> {:ok, acc}
      _ -> {:error, Enum.sort_by(violations, &elem(&1, 0))}
    end
  end

  # 066 cross-key rule: `run.models.<key>` and `run.analyze.auto_remediation_model` are checked
  # against the harness their key routes to, once every route is known.
  defp validate_routed_models(acc, violations) do
    ctx = %{harness_default: acc.harness.default, harness_routes: acc.harness.routes}

    {models, violations} =
      Enum.reduce(acc.models, {%{}, violations}, fn {phase, value}, {kept, vs} ->
        case routed_check("run.models.#{phase}", phase, value, ctx) do
          :ok -> {Map.put(kept, phase, value), vs}
          {:error, v} -> {kept, [v | vs]}
        end
      end)

    case acc.analyze do
      %{auto_remediation_model: value} ->
        case routed_check(
               "run.analyze.auto_remediation_model",
               :auto_remediation,
               value,
               ctx
             ) do
          :ok ->
            {%{acc | models: models}, violations}

          {:error, v} ->
            {%{acc | models: models, analyze: Map.delete(acc.analyze, :auto_remediation_model)},
             [v | violations]}
        end

      _ ->
        {%{acc | models: models}, violations}
    end
  end

  defp routed_check(path, key, value, ctx) do
    name = HarnessRoute.resolve(key, ctx)
    description = HarnessCatalog.fetch!(name)

    if HarnessDescription.accepts_model?(description, value),
      do: :ok,
      else: {:error, {path, value, model_refusal(name, description)}}
  end

  defp plan_stack(list) when is_list(list) do
    if Enum.all?(list, &(is_binary(&1) and String.trim(&1) != "")),
      do: :ok,
      else: {:error, "is not a list of non-blank strings"}
  end

  defp plan_stack(_), do: {:error, "is not a list of non-blank strings"}

  defp model({phase, value}, {acc, vs}) do
    key = "run.models.#{phase}"

    cond do
      phase not in @phases ->
        {acc, [{key, value, :unknown_key} | vs]}

      is_binary(value) ->
        # Acceptance is checked against the routed harness once routes are known (066).
        {%{acc | models: Map.put(acc.models, String.to_atom(phase), value)}, vs}

      true ->
        {acc, [{key, value, model_refusal()} | vs]}
    end
  end

  # `[run.harness]` (066): `default` or a routable key, each naming a catalog harness.
  defp harness({"init", value}, {acc, vs}),
    do: {acc, [{"run.harness.init", value, @init_refusal} | vs]}

  defp harness({key, value}, {acc, vs}) do
    path = "run.harness.#{key}"
    routable = Enum.map(HarnessRoute.routable_keys(), &Atom.to_string/1)

    cond do
      key != "default" and key not in routable ->
        {acc, [{path, value, :unknown_key} | vs]}

      not is_binary(value) ->
        {acc, [{path, value, "must be a string"} | vs]}

      value not in HarnessCatalog.names() ->
        {acc, [{path, value, "is not one of #{Enum.join(HarnessCatalog.names(), ", ")}"} | vs]}

      key == "default" ->
        {%{acc | harness: %{acc.harness | default: value}}, vs}

      true ->
        {%{acc | harness: %{acc.harness | routes: Map.put(acc.harness.routes, key, value)}}, vs}
    end
  end

  defp group_entry(group, field, names, {name, value}, {acc, vs}) do
    key = "run.#{group}.#{name}"

    if reason = @retired_limits[name] do
      if group == "limits",
        do: {acc, [{key, value, reason} | vs]},
        else: {acc, [{key, value, :unknown_key} | vs]}
    else
      group_entry_known(group, field, names, name, value, key, acc, vs)
    end
  end

  defp group_entry_known(group, field, names, name, value, key, acc, vs) do
    if name in names do
      case check(group, name, value) do
        {:ok, parsed} ->
          {Map.update!(acc, field, &Map.put(&1, String.to_atom(name), parsed)), vs}

        {:error, reason} ->
          {acc, [{key, value, reason} | vs]}
      end
    else
      {acc, [{key, value, :unknown_key} | vs]}
    end
  end

  # The model rule of the built-in default harness (feature 066 routes this per key in T034).
  defp default_description, do: HarnessCatalog.fetch!(HarnessCatalog.default_name())
  defp model_refusal, do: model_refusal(HarnessCatalog.default_name(), default_description())

  # The built-in default harness keeps the 065 text (`is not one of opus, sonnet`); any other
  # routed harness is named (contracts/target-file-run-harness.md).
  defp model_refusal(name, description) do
    if name == HarnessCatalog.default_name(),
      do: "is not " <> HarnessDescription.model_rule(description),
      else: "is not accepted by harness #{name} (#{HarnessDescription.model_rule(description)})"
  end

  # One rule per key. Option validators are reused, not copied (R3).
  defp check("analyze", "auto_remediation", v), do: boolean(v)

  defp check("analyze", "auto_remediation_threshold", v) do
    case Severity.parse(v) do
      {:ok, severity} -> {:ok, severity}
      :error -> {:error, "is not one of low, medium, high, critical"}
    end
  end

  defp check("analyze", "auto_remediation_attempt_limit", v),
    do: via(Remediation.Settings, :attempt_limit, v, "is not an integer from 1 to 5")

  # Shape only here; acceptance is checked against the routed harness in decode_run (066).
  defp check("analyze", "auto_remediation_model", v) when is_binary(v) and v != "",
    do: {:ok, v}

  defp check("analyze", "auto_remediation_model", _),
    do: {:error, model_refusal()}

  defp check("analyze", "auto_remediation_exhaustion_policy", v) when is_binary(v),
    do: via(Remediation.Settings, :exhaustion_policy, v, "is not one of escalate, proceed")

  defp check("analyze", "auto_remediation_exhaustion_policy", _),
    do: {:error, "is not one of escalate, proceed"}

  defp check("clarify", "interactive", v), do: boolean(v)

  defp check("clarify", "answer_timeout_s", v),
    do:
      via(InteractiveClarify.Settings, :answer_timeout_s, v, "is not an integer from 60 to 86400")

  defp check("clarify", "max_rounds", v),
    do: via(InteractiveClarify.Settings, :max_rounds, v, "is not an integer from 1 to 5")

  defp check("limits", _name, v) when is_integer(v) and v >= 1, do: {:ok, v}
  defp check("limits", _name, _v), do: {:error, "is not an integer >= 1"}

  defp check("bugfix", "max_attempts", v) do
    if Bugfix.valid_max_attempts?(v),
      do: {:ok, v},
      else: {:error, "is not an integer from 1 to 5"}
  end

  defp check("bugfix", "max_refixes", v) do
    if Bugfix.valid_max_refixes?(v),
      do: {:ok, v},
      else: {:error, "is not an integer from 0 to 3"}
  end

  defp check("bugfix", "accept_deferred", v), do: boolean(v)

  defp boolean(v) when is_boolean(v), do: {:ok, v}
  defp boolean(_), do: {:error, "is not a boolean"}

  # Run the option validator on this one key (every other field keeps its valid default).
  defp via(settings, field, value, reason) do
    input =
      case {settings, field} do
        {Remediation.Settings, :attempt_limit} -> %{attempt_limit: value}
        {Remediation.Settings, :model} -> %{model: value}
        {Remediation.Settings, :exhaustion_policy} -> %{exhaustion_policy: value}
        {InteractiveClarify.Settings, :answer_timeout_s} -> %{answer_timeout_s: value}
        {InteractiveClarify.Settings, :max_rounds} -> %{max_rounds: value}
      end

    case settings.validate(input) do
      {:ok, struct} -> {:ok, Map.fetch!(struct, field)}
      {:error, _} -> {:error, reason}
    end
  end

  @doc "Whether the snapshot sets this dotted key."
  @spec set?(t() | nil, String.t()) :: boolean()
  def set?(nil, _key), do: false
  def set?(%__MODULE__{plan_stack: stack}, "run.plan_stack"), do: stack != nil

  def set?(%__MODULE__{harness: %{default: default}}, "run.harness.default"), do: default != nil

  def set?(%__MODULE__{harness: %{routes: routes}}, "run.harness." <> key),
    do: Map.has_key?(routes, key)

  def set?(%__MODULE__{models: models}, "run.models." <> phase),
    do: Enum.any?(models, fn {k, _} -> Atom.to_string(k) == phase end)

  def set?(%__MODULE__{} = t, "run." <> rest) do
    with [group, name] <- String.split(rest, ".", parts: 2),
         {_, field, _} <- List.keyfind(@groups, group, 0) do
      t |> Map.fetch!(field) |> Enum.any?(fn {k, _} -> Atom.to_string(k) == name end)
    else
      _ -> false
    end
  end

  def set?(_t, _key), do: false

  @doc """
  The app-env entries to write, in the shape the `Config` accessors read (minutes become ms;
  models merge into `base_models`).
  """
  @spec app_env(t() | nil, %{atom() => String.t()}) :: keyword()
  def app_env(t, base_models \\ nil)
  def app_env(nil, _base), do: []

  def app_env(%__MODULE__{} = t, base_models) do
    models = base_models || Config.explicit_models()

    [
      plan_stack: t.plan_stack,
      models: if(t.models == %{}, do: nil, else: Map.merge(models, t.models)),
      auto_remediation: t.analyze[:auto_remediation],
      auto_remediation_threshold: t.analyze[:auto_remediation_threshold],
      auto_remediation_attempt_limit: t.analyze[:auto_remediation_attempt_limit],
      auto_remediation_model: t.analyze[:auto_remediation_model],
      auto_remediation_exhaustion_policy: t.analyze[:auto_remediation_exhaustion_policy],
      interactive_clarify: t.clarify[:interactive],
      clarify_answer_timeout_s: t.clarify[:answer_timeout_s],
      clarify_max_rounds: t.clarify[:max_rounds],
      harness_default: t.harness.default,
      harness_routes: if(t.harness.routes == %{}, do: nil, else: t.harness.routes),
      phase_timeout: minutes(t.limits[:phase_timeout_min]),
      implement_chunk_timeout_per_task: minutes(t.limits[:implement_chunk_timeout_per_task_min]),
      bugfix_max_attempts: t.bugfix[:max_attempts],
      bugfix_max_refixes: t.bugfix[:max_refixes],
      bugfix_accept_deferred: t.bugfix[:accept_deferred]
    ]
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
  end

  defp minutes(nil), do: nil
  defp minutes(n), do: :timer.minutes(n)

  @doc "The decoded snapshot applied at boot (`nil` when none)."
  @spec current() :: t() | nil
  def current, do: Application.get_env(:autonomous, :run_defaults)

  @doc """
  Boot-time application (called once by `Autonomous.Application.start/2`): decode the raw
  snapshot, refuse to boot on any violation, else write each value into app env. No snapshot
  writes nothing (FR-010).
  """
  @spec boot!() :: :ok
  def boot! do
    refuse_retired_app_env!()

    case decode(Application.get_env(:autonomous, :run_defaults_raw)) do
      {:ok, nil} ->
        :ok

      {:ok, %__MODULE__{} = t} ->
        Enum.each(app_env(t), fn {key, value} -> Application.put_env(:autonomous, key, value) end)
        Application.put_env(:autonomous, :run_defaults, t)
        :ok

      {:error, violations} ->
        raise InvalidError,
          message: Report.format_reason({:run_defaults_invalid, violations}),
          violations: violations
    end
  end

  # 065: a retired app-env key set by any config source aborts boot naming it.
  defp refuse_retired_app_env! do
    Enum.each(@retired_app_env, fn {key, setting} ->
      if Application.get_env(:autonomous, key) != nil do
        raise InvalidError,
          message:
            "app env #{inspect(key)} is retired (065); #{setting} is no longer honoured. Remove it.",
          violations: [{setting, Application.get_env(:autonomous, key), "is retired (065)"}]
      end
    end)
  end
end
