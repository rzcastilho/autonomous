defmodule Autonomous.HarnessCatalog do
  @moduledoc """
  The harness descriptions the orchestrator knows (feature 066, `contracts/harness-description.md`).

  `load!/0` runs once at boot, before any child starts: it reads every `*.json` in
  `priv/harnesses/` plus `config :autonomous, :harness_dirs` (extra directories; tests add
  `test/support/harnesses`), decodes each strictly (`Autonomous.HarnessDescription`) and keeps
  the result in `:persistent_term`. A malformed file, an unknown provider or a name present
  in two directories stops boot naming file and field (Principle II).

  Per-harness behaviour reads a description field; **this module and `scripts/target_file.py`
  are the only places that spell a harness name** (`default_name/0`, SC-003,
  `harness_name_guard_test`).
  """

  alias Autonomous.{Harness, HarnessDescription}

  @app :autonomous
  @key {__MODULE__, :catalog}

  defmodule InvalidError do
    @moduledoc "Raised at boot when a harness description is unusable."
    defexception [:violations]

    @impl true
    def message(%{violations: v}),
      do: "invalid harness description(s):\n" <> Enum.map_join(v, "\n", &("  " <> &1))
  end

  @doc "The built-in default harness: what a route absent everywhere resolves to."
  @spec default_name() :: String.t()
  def default_name, do: "claude"

  @doc "Directories read at boot, in order."
  @spec dirs() :: [Path.t()]
  def dirs do
    [
      Application.app_dir(@app, "priv/harnesses")
      | List.wrap(Application.get_env(@app, :harness_dirs, []))
    ]
  end

  @doc "Read, validate and store every description. Raises `InvalidError`. Returns the names."
  @spec load!() :: [String.t()]
  def load! do
    catalog = read!(dirs())
    :persistent_term.put(@key, catalog)
    names()
  end

  @doc "Read and validate `dirs` without storing; `{:ok, %{name => description}}` or `{:error, violations}`."
  @spec read([Path.t()]) ::
          {:ok, %{String.t() => HarnessDescription.t()}} | {:error, [String.t()]}
  def read(dirs) do
    provider_names = Harness.provider_names()

    files =
      for dir <- dirs, path <- Path.wildcard(Path.join(dir, "*.json")) |> Enum.sort(), do: path

    {found, violations} =
      Enum.reduce(files, {[], []}, fn path, {found, viol} ->
        case read_file(path, provider_names) do
          {:ok, d} -> {[{d, path} | found], viol}
          {:error, v} -> {found, viol ++ v}
        end
      end)

    found = Enum.reverse(found)

    dups =
      for {name, entries} <- Enum.group_by(found, fn {d, _} -> d.name end),
          length(entries) > 1 do
        "#{name}: name: present in more than one file (#{Enum.map_join(entries, ", ", &elem(&1, 1))})"
      end

    case violations ++ Enum.sort(dups) do
      [] -> {:ok, Map.new(found, fn {d, _} -> {d.name, d} end)}
      all -> {:error, all}
    end
  end

  defp read_file(path, provider_names) do
    with {:ok, body} <- File.read(path),
         {:ok, map} <- decode_json(body) do
      HarnessDescription.decode(map, path, provider_names: provider_names)
    else
      {:error, :json} -> {:error, ["#{path}: is not valid JSON"]}
      {:error, reason} -> {:error, ["#{path}: cannot be read (#{inspect(reason)})"]}
    end
  end

  defp decode_json(body) do
    case JSON.decode(body) do
      {:ok, map} -> {:ok, map}
      {:error, _} -> {:error, :json}
    end
  end

  defp read!(dirs) do
    case read(dirs) do
      {:ok, catalog} ->
        if Map.has_key?(catalog, default_name()),
          do: catalog,
          else:
            raise(InvalidError,
              violations: ["no description for the default harness #{default_name()}"]
            )

      {:error, violations} ->
        raise InvalidError, violations: violations
    end
  end

  defp catalog do
    case :persistent_term.get(@key, nil) do
      nil ->
        load!()
        :persistent_term.get(@key)

      catalog ->
        catalog
    end
  end

  @doc "Every harness name, sorted."
  @spec names() :: [String.t()]
  def names, do: catalog() |> Map.keys() |> Enum.sort()

  @doc "Every description, sorted by name."
  @spec all() :: [HarnessDescription.t()]
  def all, do: catalog() |> Map.values() |> Enum.sort_by(& &1.name)

  @doc "The description named `name`."
  @spec fetch(String.t()) :: {:ok, HarnessDescription.t()} | :error
  def fetch(name) when is_binary(name), do: Map.fetch(catalog(), name)
  def fetch(_name), do: :error

  @doc "Like `fetch/1`; raises `ArgumentError` on an unknown name (a route is validated before use)."
  @spec fetch!(String.t()) :: HarnessDescription.t()
  def fetch!(name) do
    case fetch(name) do
      {:ok, d} ->
        d

      :error ->
        raise ArgumentError,
              "unknown harness #{inspect(name)}; known: #{Enum.join(names(), ", ")}"
    end
  end

  @doc """
  The full model id behind a routed model value for `harness`: an alias the description lists as
  resolvable goes through its `resolve_env` template (read at call time; `nil` when the variable is
  unset or blank), any other non-empty string is taken as already a full id.
  """
  @spec model_id(String.t(), String.t() | nil) :: String.t() | nil
  def model_id(harness, model) when is_binary(model) and model != "" do
    %{models: %{resolvable: resolvable, resolve_env: template}} = fetch!(harness)

    if model in resolvable do
      with template when is_binary(template) <- template,
           id when is_binary(id) and id != "" <-
             System.get_env(String.replace(template, "{ALIAS}", String.upcase(model))) do
        id
      else
        _ -> nil
      end
    else
      model
    end
  end

  def model_id(_harness, _model), do: nil
end
