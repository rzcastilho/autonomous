defmodule Autonomous.RegistryTokensTest do
  use ExUnit.Case, async: true

  alias Autonomous.RegistryTokens

  @script Path.expand("../../scripts/target_file.py", __DIR__)

  describe "prefix/0 and variable/1" do
    test "prefix" do
      assert RegistryTokens.prefix() == "AUTONOMOUS_REGISTRY_TOKEN_"
    end

    test "upper-cases and maps hyphens to underscores" do
      assert RegistryTokens.variable("internal-npm") == "AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM"
      assert RegistryTokens.variable("npm") == "AUTONOMOUS_REGISTRY_TOKEN_NPM"
      assert RegistryTokens.variable("a-b-c") == "AUTONOMOUS_REGISTRY_TOKEN_A_B_C"
    end

    test "keeps digits" do
      assert RegistryTokens.variable("npm2-9x") == "AUTONOMOUS_REGISTRY_TOKEN_NPM2_9X"
    end
  end

  describe "pairs/1" do
    test "keeps prefixed variables with a value of at least 8 characters" do
      env = %{
        "AUTONOMOUS_REGISTRY_TOKEN_B" => "bbbbbbbb",
        "AUTONOMOUS_REGISTRY_TOKEN_A" => "aaaaaaaaa"
      }

      assert RegistryTokens.pairs(env) == [
               {"AUTONOMOUS_REGISTRY_TOKEN_A", "aaaaaaaaa"},
               {"AUTONOMOUS_REGISTRY_TOKEN_B", "bbbbbbbb"}
             ]
    end

    test "drops short, empty and nil values" do
      env = %{
        "AUTONOMOUS_REGISTRY_TOKEN_SHORT" => "1234567",
        "AUTONOMOUS_REGISTRY_TOKEN_EMPTY" => "",
        "AUTONOMOUS_REGISTRY_TOKEN_NIL" => nil
      }

      assert RegistryTokens.pairs(env) == []
    end

    test "drops names without the prefix" do
      env = %{"OTHER_TOKEN" => "abcdefghij", "REGISTRY_TOKEN_X" => "abcdefghij"}
      assert RegistryTokens.pairs(env) == []
    end

    test "reads only the map it is given, not the OS env" do
      System.put_env("AUTONOMOUS_REGISTRY_TOKEN_OS_ONLY", "abcdefghij")
      on_exit(fn -> System.delete_env("AUTONOMOUS_REGISTRY_TOKEN_OS_ONLY") end)
      assert RegistryTokens.pairs(%{}) == []
    end
  end

  describe "Python/Elixir derivation parity" do
    test "target_file.registry_variable equals variable/1" do
      names = ["internal-npm", "npm", "a-b-c", "npm2-9x", "0-lead", "maven-central", "x"]

      code = """
      import importlib.util, json, sys
      spec = importlib.util.spec_from_file_location("target_file", sys.argv[1])
      m = importlib.util.module_from_spec(spec)
      spec.loader.exec_module(m)
      print(json.dumps([m.registry_variable(n) for n in json.loads(sys.argv[2])]))
      """

      {out, 0} = System.cmd("python3", ["-I", "-c", code, @script, Jason.encode!(names)])
      assert Jason.decode!(out) == Enum.map(names, &RegistryTokens.variable/1)
    end
  end
end
