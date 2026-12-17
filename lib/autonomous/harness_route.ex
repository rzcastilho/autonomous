defmodule Autonomous.HarnessRoute do
  @moduledoc """
  Which harness a session runs on, and which model it gets there (feature 066,
  `data-model.md` HarnessRoute). Pure over a `RunContext` (or anything carrying
  `harness_default` / `harness_routes`) and the catalog's descriptions.

  A *key* is a pipeline phase or one of the three non-phase sessions: `specify clarify plan tasks
  analyze implement converge describe remediation auto_remediation`. `init` is not routable from
  a file or a run option (it runs before the target file exists); `scripts/autonomous init
  --harness` chooses it.

  Resolution per key: the key's own route, else the default route, else the built-in default
  harness (`HarnessCatalog.default_name/0`). No default of one harness can reach another: a
  model default is the *routed* description's.
  """

  alias Autonomous.{Config, HarnessCatalog, HarnessDescription}

  @routable ~w(specify clarify plan tasks analyze implement converge describe remediation
               auto_remediation assess review fix test)a

  @type ctx :: %{optional(atom()) => term()} | struct() | nil

  @doc "The keys a route may name, in display order."
  @spec routable_keys() :: [atom()]
  def routable_keys, do: @routable

  @doc "The harness name `key` runs on under `ctx`."
  @spec resolve(atom() | String.t(), ctx()) :: String.t()
  def resolve(key, ctx) do
    key = to_string(key)

    ctx |> routes() |> Map.get(key) || default(ctx) || HarnessCatalog.default_name()
  end

  @doc """
  The model `key` runs with under `ctx`, for display and records: the explicit choice (app env)
  or the routed harness's default. Equal to `model/4` without an explicit value; never raises on
  an unrouted key of the 065 phases.
  """
  @spec model_for(atom(), ctx()) :: String.t()
  def model_for(key, ctx), do: Config.model_for(key, resolve(key, ctx))

  @doc """
  Every harness the run may use: the default route and every per-key route, deduplicated,
  sorted. Drives preflight directories and credential checks (FR-007, FR-008).
  """
  @spec routed(ctx()) :: [String.t()]
  def routed(ctx) do
    [default(ctx) || HarnessCatalog.default_name() | ctx |> routes() |> Map.values()]
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  The integration directories the harnesses in `names` need in a target (FR-007): one
  `{harness, dir, install_hint}` per distinct directory, in `names` order, so a directory two
  harnesses share is required once and named by the first.
  """
  @spec integration_dirs([String.t()]) :: [{String.t(), String.t(), String.t()}]
  def integration_dirs(names) do
    names
    |> Enum.map(&HarnessCatalog.fetch!/1)
    |> Enum.uniq_by(& &1.integration.dir)
    |> Enum.map(&{&1.name, &1.integration.dir, &1.integration.install})
  end

  @doc """
  The model for `key`: `explicit` when the harness routed for `key` accepts it, else that
  harness's default.

    * `remediation` has no default entry of its own: it takes the routed harness's default for
      the target phase (`opts[:target]`, default `:analyze`).
    * `auto_remediation` defaults to an explicit `analyze` model when one is set (today's rule:
      the loop runs under the analyze model), else to the harness's `auto_remediation` default.
  """
  @spec model(atom(), ctx(), String.t() | nil, keyword()) ::
          {:ok, String.t()}
          | {:error, {:model_not_accepted, atom(), String.t(), String.t()}}
  def model(key, ctx, explicit, opts \\ []) do
    harness = resolve(key, ctx)
    d = HarnessCatalog.fetch!(harness)

    cond do
      is_binary(explicit) and HarnessDescription.accepts_model?(d, explicit) ->
        {:ok, explicit}

      is_binary(explicit) ->
        {:error, {:model_not_accepted, key, explicit, harness}}

      true ->
        {:ok, default_model(key, harness, opts)}
    end
  end

  defp default_model(:remediation, harness, opts),
    do: Config.model_for(Keyword.get(opts, :target, :analyze), harness)

  # An explicit analyze model was validated against the *analyze* route, so it only carries over
  # to the loop when the loop's harness accepts it too (never another harness's model).
  defp default_model(:auto_remediation, harness, _opts) do
    analyze = Map.get(Config.explicit_models(), :analyze)
    d = HarnessCatalog.fetch!(harness)

    if HarnessDescription.accepts_model?(d, analyze),
      do: analyze,
      else: Config.default_model(harness, :auto_remediation)
  end

  defp default_model(key, harness, _opts), do: Config.model_for(key, harness)

  @type violation :: {String.t(), term(), String.t() | :unknown_key}

  @doc """
  Validate the `harness:` run option of `run/1`, `run_spec/2`, `resume/2` and `continue_run/1`
  (a keyword list or a map, atom or string keys: `default` and the routable keys, each naming a
  catalog harness). Same rules and reason texts as `[run.harness]` in the target file; every
  violation is collected. `{:ok, %{default: name | nil, routes: %{key => name}}}` (routes keyed by
  string) or `{:error, [violation]}`.
  """
  @spec parse_option(term()) ::
          {:ok, %{default: String.t() | nil, routes: %{String.t() => String.t()}}}
          | {:error, [violation()]}
  def parse_option(value) when is_list(value) do
    if Keyword.keyword?(value),
      do: value |> Map.new() |> parse_option(),
      else: {:error, [{"run.harness", value, "must be a table"}]}
  end

  def parse_option(%{} = value) do
    names = HarnessCatalog.names()
    routable = Enum.map(@routable, &Atom.to_string/1)

    {parsed, violations} =
      Enum.reduce(value, {%{default: nil, routes: %{}}, []}, fn {k, v}, {acc, vs} ->
        key = to_string(k)
        path = "run.harness." <> key

        cond do
          key == "init" ->
            {acc,
             [
               {path, v,
                "is not routable: init runs before this file exists; use scripts/autonomous init --harness"}
               | vs
             ]}

          key != "default" and key not in routable ->
            {acc, [{path, v, :unknown_key} | vs]}

          not is_binary(v) ->
            {acc, [{path, v, "must be a string"} | vs]}

          v not in names ->
            {acc, [{path, v, "is not one of #{Enum.join(names, ", ")}"} | vs]}

          key == "default" ->
            {%{acc | default: v}, vs}

          true ->
            {%{acc | routes: Map.put(acc.routes, key, v)}, vs}
        end
      end)

    if violations == [],
      do: {:ok, parsed},
      else: {:error, Enum.sort_by(violations, &elem(&1, 0))}
  end

  def parse_option(other), do: {:error, [{"run.harness", other, "must be a table"}]}

  # ---- reading a context -------------------------------------------------------------

  defp default(%{harness_default: name}) when is_binary(name), do: name
  defp default(_ctx), do: nil

  defp routes(%{harness_routes: %{} = routes}), do: routes
  defp routes(_ctx), do: %{}
end
