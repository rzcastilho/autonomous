defmodule Autonomous.SessionEnv do
  @moduledoc """
  Orchestrator-only environment variables a session must not inherit (feature 068).

  The agent process inherits the container environment (`env_mode: :overlay`). Some of
  those variables configure the orchestrator's own runtime (`MIX_ENV`, release-script and
  Erlang start variables, `PHX_SERVER`) and corrupt the target's build when inherited.
  `overlay/2` yields the `SessionRequest.env` entries that unset them: a `false` value
  removes the variable in the harness process drivers. A name the target declares (manager
  or volume `env`) is set to the declared value instead.

  Pure except `declared/0`, the edge reader. The orchestrator VM is never touched.
  """

  alias Autonomous.{AppliedVolumes, DeclaredEnvironment}

  @release_names ~w(RELEASE_ROOT RELEASE_NAME RELEASE_VSN RELEASE_COMMAND RELEASE_PROG
                    RELEASE_MODE RELEASE_COOKIE RELEASE_NODE RELEASE_TMP RELEASE_VM_ARGS
                    RELEASE_REMOTE_VM_ARGS RELEASE_DISTRIBUTION RELEASE_BOOT_SCRIPT
                    RELEASE_BOOT_SCRIPT_CLEAN RELEASE_SYS_CONFIG)

  @names ~w(MIX_ENV MIX_ARCHIVES PHX_SERVER ROOTDIR BINDIR EMU PROGNAME) ++ @release_names
  @prefixes ["RELEASE_"]

  @doc "Fixed orchestrator-only names."
  @spec names() :: [String.t()]
  def names, do: @names

  @doc "Orchestrator-only name prefixes."
  @spec prefixes() :: [String.t()]
  def prefixes, do: @prefixes

  @spec orchestrator_only?(String.t()) :: boolean()
  def orchestrator_only?(name) when is_binary(name) do
    name in @names or Enum.any?(@prefixes, &String.starts_with?(name, &1))
  end

  @doc """
  Overlay entries for `SessionRequest.env`: every orchestrator-only name (the fixed list plus
  any matching name in `vm_names`) maps to its declared value, else to `false` (unset).
  """
  @spec overlay([String.t()], [{String.t(), String.t()}]) :: %{String.t() => String.t() | false}
  def overlay(vm_names, declared) do
    declared = Map.new(declared)

    (@names ++ Enum.filter(vm_names, &orchestrator_only?/1))
    |> Enum.uniq()
    |> Map.new(fn name -> {name, Map.get(declared, name, false)} end)
  end

  @doc """
  Variables the target declares: manager `env` then `[[volume]]` `env`. An unavailable
  source contributes nothing.
  """
  @spec declared() :: [{String.t(), String.t()}]
  def declared do
    managers =
      case DeclaredEnvironment.current() do
        {:ok, %{managers: managers}} -> Enum.flat_map(managers, & &1.env)
        _ -> []
      end

    volumes =
      case AppliedVolumes.current() do
        {:ok, volumes, _declaration} -> Enum.flat_map(volumes, & &1.env)
        _ -> []
      end

    managers ++ volumes
  end
end
