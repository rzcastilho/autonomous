defmodule Autonomous.Web.DeclaredEnvironmentView do
  @moduledoc """
  Pure view state for the Configuration page's declared-environment group
  (feature 054, data-model.md "Environment view state"). Manager variable values pass
  through `CredentialMask` before they reach the page; names are never masked.
  Never calls `inspect/1`; no I/O.
  """

  alias Autonomous.CredentialMask
  alias Autonomous.DeclaredEnvironment
  alias Autonomous.DeclaredEnvironment.Capabilities
  alias Autonomous.DeclaredEnvironment.Manager

  @type manager_row :: %{
          name: String.t(),
          files: [String.t()],
          path: [String.t()],
          env_labels: [String.t()],
          nothing_declared?: boolean()
        }
  @type registry_row :: %{name: String.t(), ecosystem: String.t(), url: String.t()}
  @type cap_row :: %{name: String.t(), detail: String.t() | nil}
  @type state ::
          {:unavailable, String.t()}
          | {:rows,
             %{
               tag: String.t(),
               packages: [String.t()],
               managers: [manager_row()],
               setup_count: non_neg_integer(),
               capabilities: [cap_row()],
               registries: [registry_row()]
             }}

  @doc "`decoded` is `DeclaredEnvironment.current/0`; `mask_pairs` is `CredentialMask.pairs/0`."
  @spec state({:ok, DeclaredEnvironment.t()} | {:error, String.t()}, CredentialMask.pairs()) ::
          state()
  def state({:error, reason}, _mask_pairs), do: {:unavailable, reason}

  def state({:ok, %DeclaredEnvironment{} = de}, mask_pairs) do
    {:rows,
     %{
       tag: de.tag,
       packages: de.packages,
       managers: Enum.map(de.managers, &manager_row(&1, mask_pairs)),
       setup_count: de.setup_count,
       capabilities: capability_rows(de.capabilities),
       registries: Enum.map(de.registries, &registry_row(&1, mask_pairs))
     }}
  end

  # Order is fixed: web, desktop, android, docker; only the ones that are on.
  defp capability_rows(%Capabilities{} = c) do
    [
      c.web && %{name: "web", detail: "playwright " <> c.web},
      c.desktop && %{name: "desktop", detail: nil},
      c.android && %{name: "android", detail: nil},
      c.docker && %{name: "docker", detail: nil}
    ]
    |> Enum.filter(& &1)
  end

  defp registry_row(%DeclaredEnvironment.Registry{} = r, mask_pairs),
    do: %{name: r.name, ecosystem: r.ecosystem, url: CredentialMask.mask(r.url, mask_pairs)}

  defp manager_row(%Manager{} = m, mask_pairs) do
    %{
      name: m.name,
      files: m.files,
      path: m.path,
      env_labels: Enum.map(m.env, fn {name, value} -> env_label(name, value, mask_pairs) end),
      nothing_declared?: m.files == [] and m.path == [] and m.env == []
    }
  end

  defp env_label(name, value, mask_pairs), do: "#{name}=#{CredentialMask.mask(value, mask_pairs)}"
end
