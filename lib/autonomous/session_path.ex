defmodule Autonomous.SessionPath do
  @moduledoc """
  Pure `PATH` composition for agent sessions (feature 053, contracts/session-path.md).

  The Erlang VM prepends its own `erts-*/bin:bin` to the `PATH` that sessions inherit, and
  in the dev shape `mise exec` puts the orchestrator's toolchain first. An image-only `PATH`
  therefore cannot put a manager's tools first in a session. The launch env carries the
  prefix instead: declared volume directories, then the target image's manager `path`
  directories, then whatever the VM inherited.
  """

  @type env :: %{optional(String.t()) => String.t() | nil}

  @doc """
  The session `PATH`, or `nil` when neither `AUTONOMOUS_VOLUME_PATH` nor
  `AUTONOMOUS_TARGET_PATH` has a directory (the launch env then sets no `PATH`).

  Result order: volume dirs, target dirs, inherited `PATH` dirs. Empty entries are dropped
  and the first occurrence of each directory is kept.
  """
  @spec prefixed(env()) :: String.t() | nil
  def prefixed(env) do
    volume = dirs(env["AUTONOMOUS_VOLUME_PATH"])
    target = dirs(env["AUTONOMOUS_TARGET_PATH"])

    if volume == [] and target == [] do
      nil
    else
      (volume ++ target ++ dirs(env["PATH"]))
      |> Enum.uniq()
      |> Enum.join(":")
    end
  end

  defp dirs(nil), do: []
  defp dirs(value), do: value |> String.split(":") |> Enum.reject(&(&1 == ""))
end
