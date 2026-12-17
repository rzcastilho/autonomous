defmodule Autonomous.SessionEnvTest do
  use ExUnit.Case, async: true

  alias Autonomous.{Capability, HarnessCatalog, SessionEnv, ShellTimeouts}

  @fixed ~w(MIX_ENV MIX_ARCHIVES PHX_SERVER ROOTDIR BINDIR EMU PROGNAME)
  @release ~w(RELEASE_ROOT RELEASE_NAME RELEASE_VSN RELEASE_COMMAND RELEASE_PROG RELEASE_MODE
              RELEASE_COOKIE RELEASE_NODE RELEASE_TMP RELEASE_VM_ARGS RELEASE_REMOTE_VM_ARGS
              RELEASE_DISTRIBUTION RELEASE_BOOT_SCRIPT RELEASE_BOOT_SCRIPT_CLEAN
              RELEASE_SYS_CONFIG)

  describe "names/0 and prefixes/0" do
    test "names is the fixed list plus the 15 release-script names" do
      assert Enum.sort(SessionEnv.names()) == Enum.sort(@fixed ++ @release)
    end

    test "prefixes is RELEASE_" do
      assert SessionEnv.prefixes() == ["RELEASE_"]
    end
  end

  describe "orchestrator_only?/1" do
    test "true for a listed name and for any RELEASE_ name" do
      for n <- @fixed ++ @release ++ ["RELEASE_SOMETHING_NEW"],
          do: assert(SessionEnv.orchestrator_only?(n), n)
    end

    test "false for toolchain defaults and unrelated names" do
      for n <- ~w(MIX_HOME HEX_HOME PATH HOME MISE_DATA_DIR RELEASE MIX_ENVX XRELEASE_ROOT),
          do: refute(SessionEnv.orchestrator_only?(n), n)
    end
  end

  describe "overlay/2" do
    test "maps every listed name to false when nothing is declared" do
      overlay = SessionEnv.overlay([], [])
      assert Map.keys(overlay) |> Enum.sort() == Enum.sort(SessionEnv.names())
      assert Enum.all?(overlay, fn {_k, v} -> v == false end)
    end

    test "keeps a declared value" do
      overlay = SessionEnv.overlay([], [{"MIX_ENV", "test"}])
      assert overlay["MIX_ENV"] == "test"
      assert overlay["MIX_ARCHIVES"] == false
    end

    test "keeps a declared empty string as empty string" do
      assert SessionEnv.overlay([], [{"MIX_ENV", ""}])["MIX_ENV"] == ""
    end

    test "also removes extra RELEASE_ names seen in the VM environment" do
      overlay = SessionEnv.overlay(["RELEASE_CUSTOM_X", "HOME", "MIX_HOME"], [])
      assert overlay["RELEASE_CUSTOM_X"] == false
      refute Map.has_key?(overlay, "HOME")
      refute Map.has_key?(overlay, "MIX_HOME")
    end

    test "ignores declared names that are not orchestrator-only" do
      overlay = SessionEnv.overlay([], [{"CARGO_TARGET_DIR", "/x"}])
      refute Map.has_key?(overlay, "CARGO_TARGET_DIR")
    end
  end

  describe "invariants" do
    test "list is disjoint from toolchain defaults" do
      for n <- ~w(MIX_HOME HEX_HOME PATH), do: refute(SessionEnv.orchestrator_only?(n))
      refute Enum.any?(SessionEnv.names(), &String.starts_with?(&1, "MISE_"))
    end

    test "list is disjoint from capability, registry, credential and shell-timeout names" do
      cap = Capability.all() |> Enum.flat_map(& &1.variables) |> Enum.map(&elem(&1, 0))
      cred = HarnessCatalog.all() |> Enum.flat_map(& &1.credentials.env)
      timeouts = ShellTimeouts.for_deadline(3_600_000) |> Map.keys()

      for n <- cap ++ cred ++ timeouts ++ ["AUTONOMOUS_REGISTRY_TOKEN_FOO"],
          do: refute(SessionEnv.orchestrator_only?(n), n)

      refute Enum.any?(SessionEnv.names(), &String.starts_with?(&1, "AUTONOMOUS_REGISTRY_TOKEN_"))
    end

    test "every name is a valid variable name" do
      for n <- SessionEnv.names(), do: assert(n =~ ~r/^[A-Z_][A-Z0-9_]*$/)
    end
  end
end
