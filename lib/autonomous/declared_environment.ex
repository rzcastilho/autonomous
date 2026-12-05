defmodule Autonomous.DeclaredEnvironment do
  @moduledoc """
  The environment the container was built from, as declared in the target's
  `.autonomous.toml` (feature 054, contracts/declared-environment.md).

  The host wrapper hands it to the VM as one `AUTONOMOUS_DECLARED_ENV` JSON value
  (`version: 1`); `config/runtime.exs` captures it into app env at boot. This module
  decodes it. Pure except `current/0`, the single app-env read. Never raises and never
  returns a partial struct: a bad value is `{:error, reason}`, shown on the page.
  """

  defmodule Manager do
    @moduledoc "One declared manager: name, files, exported `PATH` directories and variables."
    @enforce_keys [:name]
    defstruct [:name, files: [], path: [], env: []]

    @type t :: %__MODULE__{
            name: String.t(),
            files: [String.t()],
            path: [String.t()],
            env: [{String.t(), String.t()}]
          }
  end

  defmodule Capabilities do
    @moduledoc """
    The capabilities the image was built with (feature 055): the Playwright version when
    `web` is on (`nil` when off) and a boolean per other capability. All off by default.
    """
    defstruct web: nil, desktop: false, android: false, docker: false

    @type t :: %__MODULE__{
            web: String.t() | nil,
            desktop: boolean(),
            android: boolean(),
            docker: boolean()
          }
  end

  defmodule Registry do
    @moduledoc "One declared package registry (feature 060): name, ecosystem and URL only."
    @enforce_keys [:name, :ecosystem, :url]
    defstruct [:name, :ecosystem, :url]

    @type t :: %__MODULE__{name: String.t(), ecosystem: String.t(), url: String.t()}
  end

  @enforce_keys [:tag, :setup_count]
  defstruct [
    :tag,
    :setup_count,
    packages: [],
    managers: [],
    capabilities: struct(Capabilities),
    registries: []
  ]

  @type t :: %__MODULE__{
          tag: String.t(),
          packages: [String.t()],
          managers: [Manager.t()],
          setup_count: non_neg_integer(),
          capabilities: Capabilities.t(),
          registries: [Registry.t()]
        }

  @env_var "AUTONOMOUS_DECLARED_ENV"

  @doc "Decodes the `AUTONOMOUS_DECLARED_ENV` value; `nil`/`\"\"` mean it was not set."
  @spec parse(String.t() | nil) :: {:ok, t()} | {:error, String.t()}
  def parse(nil), do: {:error, "#{@env_var} is not set"}
  def parse(""), do: {:error, "#{@env_var} is not set"}

  def parse(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = doc} -> from_document(doc)
      {:ok, _} -> {:error, "unexpected shape"}
      {:error, _} -> {:error, "#{@env_var} is not valid JSON"}
    end
  end

  def parse(_), do: {:error, "#{@env_var} is not valid JSON"}

  @doc "Decodes the value captured at boot into `:autonomous, :declared_environment`."
  @spec current() :: {:ok, t()} | {:error, String.t()}
  def current, do: parse(Application.get_env(:autonomous, :declared_environment))

  defp from_document(doc) do
    with :ok <- check_version(doc),
         {:ok, tag} <- fetch_tag(doc),
         {:ok, packages} <- fetch_strings(doc, "apt", "apt"),
         {:ok, managers} <- fetch_managers(doc),
         {:ok, setup_count} <- fetch_setup_count(doc),
         {:ok, capabilities} <- fetch_capabilities(doc),
         {:ok, registries} <- fetch_registries(doc) do
      {:ok,
       %__MODULE__{
         tag: tag,
         packages: packages,
         managers: managers,
         setup_count: setup_count,
         capabilities: capabilities,
         registries: registries
       }}
    end
  end

  # Absent = no registries declared (feature 060); extra keys inside an entry are ignored.
  defp fetch_registries(doc) when not is_map_key(doc, "registries"), do: {:ok, []}

  defp fetch_registries(%{"registries" => list}) when is_list(list) do
    list
    |> Enum.reduce_while({:ok, []}, fn
      %{"name" => n, "ecosystem" => e, "url" => u}, {:ok, acc}
      when is_binary(n) and is_binary(e) and is_binary(u) ->
        {:cont, {:ok, [%Registry{name: n, ecosystem: e, url: u} | acc]}}

      _, _ ->
        {:halt, malformed("registries")}
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end

  defp fetch_registries(_), do: malformed("registries")

  # Absent = a pre-055 start: all off, never an error (FR-022).
  defp fetch_capabilities(doc) when not is_map_key(doc, "capabilities"),
    do: {:ok, %Capabilities{}}

  defp fetch_capabilities(%{
         "capabilities" => %{
           "web" => web,
           "desktop" => desktop,
           "android" => android,
           "docker" => docker
         }
       })
       when (is_nil(web) or is_binary(web)) and is_boolean(desktop) and is_boolean(android) and
              is_boolean(docker) do
    if is_nil(web) or Regex.match?(~r/\A\d+\.\d+\.\d+\z/, web),
      do: {:ok, %Capabilities{web: web, desktop: desktop, android: android, docker: docker}},
      else: malformed("capabilities")
  end

  defp fetch_capabilities(_), do: malformed("capabilities")

  defp check_version(%{"version" => 1}), do: :ok

  defp check_version(%{"version" => version}),
    do: {:error, "unsupported version #{format_version(version)}"}

  defp check_version(_), do: {:error, "missing version"}

  defp fetch_tag(%{"tag" => tag}) when is_binary(tag) and tag != "", do: {:ok, tag}
  defp fetch_tag(_), do: malformed("tag")

  defp fetch_setup_count(%{"setup_count" => n}) when is_integer(n) and n >= 0, do: {:ok, n}
  defp fetch_setup_count(_), do: malformed("setup_count")

  defp fetch_strings(doc, key, path) do
    case doc do
      %{^key => list} when is_list(list) ->
        if Enum.all?(list, &is_binary/1), do: {:ok, list}, else: malformed(path)

      _ ->
        malformed(path)
    end
  end

  defp fetch_managers(%{"managers" => managers}) when is_list(managers) do
    managers
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {entry, n}, {:ok, acc} ->
      case manager(entry, n) do
        {:ok, manager} -> {:cont, {:ok, [manager | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end

  defp fetch_managers(_), do: malformed("managers")

  defp manager(%{} = entry, n) do
    prefix = "managers[#{n}]"

    with {:ok, name} <- manager_name(entry, prefix),
         {:ok, files} <- optional_strings(entry, "files", prefix),
         {:ok, path} <- optional_strings(entry, "path", prefix),
         {:ok, env} <- optional_env(entry, prefix) do
      {:ok, %Manager{name: name, files: files, path: path, env: env}}
    end
  end

  defp manager(_, n), do: malformed("managers[#{n}]")

  defp manager_name(%{"name" => name}, _prefix) when is_binary(name), do: {:ok, name}
  defp manager_name(_, prefix), do: malformed("#{prefix}.name")

  defp optional_strings(entry, key, prefix) do
    if Map.has_key?(entry, key),
      do: fetch_strings(entry, key, "#{prefix}.#{key}"),
      else: {:ok, []}
  end

  defp optional_env(entry, prefix) do
    case Map.fetch(entry, "env") do
      :error ->
        {:ok, []}

      {:ok, pairs} when is_list(pairs) ->
        if Enum.all?(pairs, &match?([k, v] when is_binary(k) and is_binary(v), &1)),
          do: {:ok, Enum.map(pairs, fn [k, v] -> {k, v} end)},
          else: malformed("#{prefix}.env")

      {:ok, _} ->
        malformed("#{prefix}.env")
    end
  end

  defp malformed(path), do: {:error, "missing or malformed #{path}"}

  defp format_version(version) when is_binary(version) or is_number(version),
    do: to_string(version)

  defp format_version(_), do: "(non-scalar)"
end
