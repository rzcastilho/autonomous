defmodule Autonomous.Capability do
  @moduledoc """
  The capabilities `[image.capabilities]` in `.autonomous.toml` can switch on, as the
  orchestrator describes them to a session (feature 067).

  `variables` and `path_suffix` mirror `scripts/capabilities.py` `REGISTRY`, which stays the
  single source (guarded by `capability_registry_parity_test`). `aliases` are the fixed names a
  `## NEEDS HUMAN` bullet may use for a capability
  (specs/067-fixed-environment-misclassification/contracts/declared-capability-escalation.md).

  Pure except `declared/0`, the single edge read.
  """

  alias Autonomous.DeclaredEnvironment
  alias Autonomous.DeclaredEnvironment.Capabilities

  @enforce_keys [:name]
  defstruct [:name, variables: [], path_suffix: [], aliases: []]

  @type name :: :web | :desktop | :android | :docker
  @type t :: %__MODULE__{
          name: name(),
          variables: [{String.t(), String.t()}],
          path_suffix: [String.t()],
          aliases: [String.t()]
        }

  # Registry order: web, desktop, android, docker. Plain maps here; a module cannot expand
  # its own struct in an attribute.
  @rows [
    %{
      name: :web,
      variables: [
        {"PLAYWRIGHT_BROWSERS_PATH", "/opt/ms-playwright"},
        {"PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD", "1"},
        {"NODE_PATH", "/usr/lib/node_modules"}
      ],
      path_suffix: [],
      aliases: [
        "playwright",
        "@playwright/test",
        "playwright-core",
        "playwright browsers",
        "ms-playwright",
        "chromium",
        "chrome",
        "google-chrome",
        "firefox",
        "webkit",
        "browsers",
        "playwright_browsers_path"
      ]
    },
    %{
      name: :desktop,
      variables: [],
      path_suffix: [],
      aliases: [
        "xvfb",
        "xvfb-run",
        "x11",
        "x server",
        "virtual display",
        "display",
        "novnc",
        "x11vnc",
        "vnc",
        "xdotool"
      ]
    },
    %{
      name: :android,
      variables: [
        {"ANDROID_HOME", "/opt/android"},
        {"ANDROID_SDK_ROOT", "/opt/android"},
        {"ANDROID_AVD_HOME", "/opt/android/avd"}
      ],
      path_suffix: [
        "/opt/android/cmdline-tools/latest/bin",
        "/opt/android/platform-tools",
        "/opt/android/emulator"
      ],
      aliases: [
        "android",
        "android sdk",
        "android-sdk",
        "android_home",
        "android_sdk_root",
        "adb",
        "emulator",
        "android emulator",
        "sdkmanager",
        "avdmanager",
        "platform-tools",
        "cmdline-tools"
      ]
    },
    %{
      name: :docker,
      variables: [],
      path_suffix: [],
      aliases: [
        "docker",
        "docker compose",
        "docker-compose",
        "compose",
        "docker buildx",
        "buildx",
        "docker engine",
        "container engine",
        "dockerd",
        "docker_host"
      ]
    }
  ]

  @version_suffix ~r/(?<=.)@\d+(\.[0-9A-Za-z+-]+)*\z/

  @doc "Every row, in registry order."
  @spec all() :: [t()]
  def all, do: Enum.map(@rows, &struct!(__MODULE__, &1))

  @doc "The row of a capability."
  @spec fetch(atom()) :: {:ok, t()} | :error
  def fetch(name) do
    case Enum.find(all(), &(&1.name == name)) do
      nil -> :error
      row -> {:ok, row}
    end
  end

  @doc "Names of the capabilities that are on, in registry order."
  @spec on(Capabilities.t() | nil) :: [name()]
  def on(nil), do: []

  def on(%Capabilities{} = caps) do
    for %{name: name} <- @rows, on?(caps, name), do: name
  end

  @doc "The capabilities the image was built with, `nil` when that is not known."
  @spec declared() :: Capabilities.t() | nil
  def declared do
    case DeclaredEnvironment.current() do
      {:ok, declared} -> declared.capabilities
      {:error, _reason} -> nil
    end
  end

  @doc """
  The capability that is on and that `name` is an alias of. A name carrying `@<version>` is
  compared without it; for `web` that version must also equal the declared one, so a real
  version mismatch is never reported as declared.
  """
  @spec match(String.t(), Capabilities.t() | nil) :: {:ok, name()} | :none
  def match(name, caps) do
    normalized = name |> String.trim() |> String.downcase()
    {base, version} = split_version(normalized)
    enabled = on(caps)

    @rows
    |> Enum.find(&(&1.name in enabled and base in &1.aliases))
    |> case do
      nil -> :none
      %{name: :web} when version != nil and version != caps.web -> :none
      %{name: cap} -> {:ok, cap}
    end
  end

  defp split_version(name) do
    case Regex.run(@version_suffix, name, return: :index) do
      [{at, len} | _] ->
        {binary_part(name, 0, at), binary_part(name, at + 1, len - 1)}

      nil ->
        {name, nil}
    end
  end

  defp on?(caps, :web), do: caps.web != nil
  defp on?(caps, name), do: Map.fetch!(caps, name)
end
