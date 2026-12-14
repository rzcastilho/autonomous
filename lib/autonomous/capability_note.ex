defmodule Autonomous.CapabilityNote do
  @moduledoc """
  The prompt block telling a session which capabilities its image was built with and where
  each one lives (feature 067, contracts/session-prompt.md §3). Pure.

  Every registry value (variable names and values, `PATH` directories) is read from
  `Autonomous.Capability`; only the surrounding prose is typed here.
  """

  alias Autonomous.{Capability, Prompts}
  alias Autonomous.DeclaredEnvironment.Capabilities

  @doc """
  `""` when no capability is on, otherwise a leading blank line, the header pack and one
  bullet per capability on, in registry order.

  `:engine_note?` — the container-engine note follows in the same prompt, so the docker
  bullet only points to it (FR-007).
  """
  @spec render(Capabilities.t() | nil, keyword()) :: String.t()
  def render(caps, opts \\ []) do
    case Capability.on(caps) do
      [] ->
        ""

      names ->
        engine_note? = Keyword.get(opts, :engine_note?, false)
        bullets = Enum.map_join(names, "\n", &bullet(&1, caps, engine_note?))

        "\n\n" <> String.trim_trailing(Prompts.load("capabilities")) <> "\n\n" <> bullets
    end
  end

  defp bullet(:web, %{web: version}, _engine_note?) do
    [{browsers, browsers_dir}, {skip, skip_value}, {node, node_dir}] = variables(:web)

    "- `web`: Playwright #{version} with Chromium, Firefox and WebKit. Browsers are in " <>
      "`#{browsers}` (`#{browsers_dir}`); automatic browser download is off " <>
      "(`#{skip}=#{skip_value}`), so do not run a browser install. The global package is on " <>
      "`#{node}` (`#{node_dir}`). The project's Playwright package must pin exactly " <>
      "#{version}; if it pins another version, change the project's pin, or name " <>
      "`image.capabilities.web.playwright` (with both versions) in `## NEEDS HUMAN`."
  end

  defp bullet(:desktop, _caps, _engine_note?) do
    "- `desktop`: a virtual X display stack (Xvfb, `xvfb-run`, x11vnc, noVNC). Use `DISPLAY` " <>
      "when it is set, otherwise `xvfb-run`."
  end

  defp bullet(:android, _caps, _engine_note?) do
    {:ok, row} = Capability.fetch(:android)
    [{home, home_dir}, {sdk, sdk_dir}, {avd, avd_dir}] = row.variables
    dirs = Enum.map_join(row.path_suffix, ", ", &"`#{&1}`")

    "- `android`: the Android SDK in `#{home}` (`#{home_dir}`) / `#{sdk}` (`#{sdk_dir}`), " <>
      "AVDs in `#{avd}` (`#{avd_dir}`); `adb`, `sdkmanager` and `emulator` are on `PATH` " <>
      "(#{dirs})."
  end

  defp bullet(:docker, _caps, true) do
    "- `docker`: a container engine is available; how to reach and use it is in the " <>
      "container-engine note below."
  end

  defp bullet(:docker, _caps, false) do
    "- `docker`: the `docker` client with `compose` and `buildx`; the engine is reached " <>
      "through `DOCKER_HOST`."
  end

  defp variables(name) do
    {:ok, row} = Capability.fetch(name)
    row.variables
  end
end
