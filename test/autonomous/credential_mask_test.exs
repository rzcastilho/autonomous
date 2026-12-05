defmodule Autonomous.CredentialMaskTest do
  use ExUnit.Case, async: false

  alias Autonomous.CredentialMask

  test "names/0 is the union of every harness's credential variables and the publishing tokens" do
    names = CredentialMask.names()

    # claude (shipped) and stub (test-only) descriptions, then the publishing tokens
    assert names ==
             ~w(CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN STUB_API_KEY GH_TOKEN GITHUB_TOKEN)

    for d <- Autonomous.HarnessCatalog.all(), name <- d.credentials.env, do: assert(name in names)
  end

  test "a harness's own credential value is masked under its variable name" do
    env = %{"STUB_API_KEY" => "stub-secret-123456"}
    pairs = CredentialMask.pairs(&Map.get(env, &1))
    assert CredentialMask.mask("key=stub-secret-123456", pairs) == "key=[masked:STUB_API_KEY]"
  end

  describe "pairs/1" do
    test "drops short and unset values, longest first" do
      env = %{
        "GH_TOKEN" => "ghp_12345678",
        "ANTHROPIC_API_KEY" => "short",
        "GITHUB_TOKEN" => "ghp_12345678901234"
      }

      assert CredentialMask.pairs(&Map.get(env, &1)) ==
               [{"GITHUB_TOKEN", "ghp_12345678901234"}, {"GH_TOKEN", "ghp_12345678"}]
    end

    test "default pairs include the captured publishing tokens and host login token" do
      previous = Application.fetch_env(:autonomous, :publish_env)

      Application.put_env(:autonomous, :publish_env, %{
        "GH_TOKEN" => "ghp_captured_token",
        "GITHUB_TOKEN" => "short"
      })

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:autonomous, :publish_env, value)
          :error -> Application.delete_env(:autonomous, :publish_env)
        end
      end)

      pairs = CredentialMask.pairs()
      assert {"GH_TOKEN", "ghp_captured_token"} in pairs
      refute Enum.any?(pairs, fn {name, _} -> name == "GITHUB_TOKEN" end)
    end

    test "host login token is masked under the GH_CONFIG_DIR name" do
      Application.put_env(:autonomous, :publish_login_token, "gho_hostlogintoken")
      on_exit(fn -> Application.delete_env(:autonomous, :publish_login_token) end)

      assert {"GH_CONFIG_DIR", "gho_hostlogintoken"} in CredentialMask.pairs()
    end

    test "reads the real environment by default" do
      assert is_list(CredentialMask.pairs())
    end
  end

  describe "mask/2" do
    @pairs [{"GITHUB_TOKEN", "ghp_12345678901234"}, {"GH_TOKEN", "ghp_12345678"}]

    test "replaces every occurrence, longest first, across nesting" do
      term = %{
        "ghp_12345678" => ["x ghp_12345678901234 y", %{"k" => "ghp_12345678 ghp_12345678"}],
        n: 3
      }

      assert CredentialMask.mask(term, @pairs) == %{
               "[masked:GH_TOKEN]" => [
                 "x [masked:GITHUB_TOKEN] y",
                 %{"k" => "[masked:GH_TOKEN] [masked:GH_TOKEN]"}
               ],
               n: 3
             }
    end

    test "non-strings untouched; no pairs is identity" do
      assert CredentialMask.mask({:a, 1, nil, 2.0}, @pairs) == {:a, 1, nil, 2.0}
      assert CredentialMask.mask("ghp_12345678", []) == "ghp_12345678"
    end
  end

  describe "registry tokens (feature 060)" do
    @npm "AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM"
    @mvn "AUTONOMOUS_REGISTRY_TOKEN_MAVEN_CENTRAL"

    setup do
      previous = Map.new([@npm, @mvn], &{&1, System.get_env(&1)})

      on_exit(fn ->
        for {name, value} <- previous do
          if value, do: System.put_env(name, value), else: System.delete_env(name)
        end
      end)

      System.delete_env(@npm)
      System.delete_env(@mvn)
    end

    test "pairs/0 includes every registry token of the environment under its own name" do
      System.put_env(@npm, "npm-secret-1234")
      System.put_env(@mvn, "maven-secret-5678")

      pairs = CredentialMask.pairs()
      assert {@npm, "npm-secret-1234"} in pairs
      assert {@mvn, "maven-secret-5678"} in pairs
    end

    test "values under 8 characters are skipped" do
      System.put_env(@npm, "short")
      System.put_env(@mvn, "1234567")

      refute Enum.any?(CredentialMask.pairs(), fn {name, _} -> name in [@npm, @mvn] end)
    end

    test "registry pairs sort with the others, longest value first" do
      System.put_env(@npm, "npm-secret-1234")
      System.put_env(@mvn, "maven-secret-5678-longer")

      lengths = for {_, v} <- CredentialMask.pairs(), do: byte_size(v)
      assert lengths == Enum.sort(lengths, :desc)
    end

    test "pairs/1 with an explicit env_fun never reads registry variables" do
      System.put_env(@npm, "npm-secret-1234")
      assert CredentialMask.pairs(fn _ -> nil end) == []
    end

    test "a token shared by two variables is masked once, under one name" do
      System.put_env(@npm, "same-token-1234")
      System.put_env(@mvn, "same-token-1234")

      assert length(for {_, "same-token-1234"} = p <- CredentialMask.pairs(), do: p) == 1
    end

    test "mask/2 recurses into tuples, leaving atoms and numbers alone" do
      pairs = [{@npm, "npm-secret-1234"}]

      reason = {:session_died, :ended_early, "stderr: npm-secret-1234 rejected", 3, [nil, :ok]}

      assert CredentialMask.mask(reason, pairs) ==
               {:session_died, :ended_early, "stderr: [masked:#{@npm}] rejected", 3, [nil, :ok]}
    end

    test "mask/2 masks inside nested tuples, maps and lists of a failure term" do
      pairs = [{@npm, "npm-secret-1234"}]
      term = {:failed, %{excerpt: ["a npm-secret-1234", {:x, "npm-secret-1234"}]}}

      assert CredentialMask.mask(term, pairs) ==
               {:failed, %{excerpt: ["a [masked:#{@npm}]", {:x, "[masked:#{@npm}]"}]}}
    end
  end
end
