defmodule Autonomous.PublishAuthTest do
  use ExUnit.Case, async: false

  alias Autonomous.PublishAuth

  defp facts(overrides \\ []) do
    Map.merge(
      %{agent: {:keys, 1}, token?: false, login: :present, remote_scheme: :ssh},
      Map.new(overrides)
    )
  end

  describe "push_mode/1 (research R5)" do
    test "agent with a key and an ssh remote pushes over ssh, token or not" do
      assert PublishAuth.push_mode(facts()) == :ssh
      assert PublishAuth.push_mode(facts(token?: true)) == :ssh
      assert PublishAuth.push_mode(facts(agent: {:keys, 3})) == :ssh
    end

    test "no usable agent and a token falls back to https" do
      for agent <- [:absent, :unreachable, {:keys, 0}] do
        assert PublishAuth.push_mode(facts(agent: agent, token?: true)) == :https_token
      end
    end

    test "an https remote needs the token even with an agent" do
      assert PublishAuth.push_mode(facts(remote_scheme: :https, token?: true)) == :https_token
      assert PublishAuth.push_mode(facts(remote_scheme: :https)) == :unavailable
    end

    test "no agent and no token is unavailable" do
      for agent <- [:absent, :unreachable, {:keys, 0}] do
        assert PublishAuth.push_mode(facts(agent: agent)) == :unavailable
      end
    end

    test "a non-network remote needs no credential" do
      assert PublishAuth.push_mode(facts(agent: :absent, remote_scheme: :other)) == :ssh
    end
  end

  describe "assess/1" do
    test "everything present is ok" do
      assert PublishAuth.assess(facts()) == :ok
    end

    test "token-only is ok" do
      assert PublishAuth.assess(facts(agent: :absent, login: :absent, token?: true)) == :ok
    end

    test "each push cause" do
      assert PublishAuth.assess(facts(agent: :absent)) ==
               {:error, [{:publish_credential_missing, :push, :no_agent}]}

      assert PublishAuth.assess(facts(agent: {:keys, 0})) ==
               {:error, [{:publish_credential_missing, :push, :agent_no_keys}]}

      assert PublishAuth.assess(facts(agent: :unreachable)) ==
               {:error, [{:publish_credential_missing, :push, :agent_unreachable}]}

      assert PublishAuth.assess(facts(remote_scheme: :https)) ==
               {:error, [{:publish_credential_missing, :push, :https_remote_no_token}]}
    end

    test "each pr cause" do
      assert PublishAuth.assess(facts(login: :absent)) ==
               {:error, [{:publish_credential_missing, :pr, :no_login}]}

      assert PublishAuth.assess(facts(login: :keyring_only)) ==
               {:error, [{:publish_credential_missing, :pr, :keyring_only}]}
    end

    test "a token satisfies the pr credential" do
      assert PublishAuth.assess(facts(login: :absent, token?: true)) == :ok
      assert PublishAuth.assess(facts(login: :keyring_only, token?: true)) == :ok
    end

    test "both credentials are evaluated and every problem is returned, push first" do
      assert PublishAuth.assess(facts(agent: :absent, login: :absent)) ==
               {:error,
                [
                  {:publish_credential_missing, :push, :no_agent},
                  {:publish_credential_missing, :pr, :no_login}
                ]}
    end
  end

  describe "command_env/3 (data-model CommandEnv)" do
    @publish %{
      "SSH_AUTH_SOCK" => "/run/autonomous/ssh-agent.sock",
      "GH_CONFIG_DIR" => "/run/autonomous/gh",
      "GH_TOKEN" => "ghp_example_token_value",
      "GITHUB_TOKEN" => nil
    }

    test ":git over ssh adds no args and passes the agent socket, batch ssh, no prompts" do
      {args, env} = PublishAuth.command_env(@publish, :git, :ssh)
      assert args == []

      assert Map.new(env) == %{
               "SSH_AUTH_SOCK" => "/run/autonomous/ssh-agent.sock",
               "GIT_SSH_COMMAND" => "ssh -o BatchMode=yes",
               "GIT_TERMINAL_PROMPT" => "0"
             }
    end

    test ":git over ssh omits the socket when none was captured" do
      {_args, env} = PublishAuth.command_env(%{@publish | "SSH_AUTH_SOCK" => nil}, :git, :ssh)
      refute List.keymember?(env, "SSH_AUTH_SOCK", 0)
    end

    test ":git https_token rewrites ssh urls and uses the gh credential helper" do
      {args, env} = PublishAuth.command_env(@publish, :git, :https_token)

      assert args == [
               "-c",
               "url.https://github.com/.pushInsteadOf=git@github.com:",
               "-c",
               "credential.helper=",
               "-c",
               "credential.https://github.com.helper=!gh auth git-credential"
             ]

      assert Map.new(env) == %{
               "GH_TOKEN" => "ghp_example_token_value",
               "GIT_TERMINAL_PROMPT" => "0"
             }
    end

    test ":git https_token falls back to GITHUB_TOKEN" do
      publish = %{@publish | "GH_TOKEN" => nil, "GITHUB_TOKEN" => "ghs_other_token_value"}
      {_args, env} = PublishAuth.command_env(publish, :git, :https_token)
      assert List.keyfind(env, "GH_TOKEN", 0) == {"GH_TOKEN", "ghs_other_token_value"}
    end

    test ":gh passes config dir, token and non-interactive switches" do
      {args, env} = PublishAuth.command_env(@publish, :gh, :ignored)
      assert args == []

      assert Map.new(env) == %{
               "GH_CONFIG_DIR" => "/run/autonomous/gh",
               "GH_TOKEN" => "ghp_example_token_value",
               "GH_PROMPT_DISABLED" => "1",
               "GH_NO_UPDATE_NOTIFIER" => "1",
               "GH_SPINNER_DISABLED" => "1"
             }
    end

    test ":gh omits unset values" do
      {_args, env} =
        PublishAuth.command_env(%{@publish | "GH_CONFIG_DIR" => nil, "GH_TOKEN" => nil}, :gh, :x)

      refute List.keymember?(env, "GH_CONFIG_DIR", 0)
      refute List.keymember?(env, "GH_TOKEN", 0)
    end
  end

  # ---- facts/1 (impure boundary, injected seams) ------------------------------

  describe "facts/1" do
    @none %{
      "SSH_AUTH_SOCK" => nil,
      "GH_CONFIG_DIR" => nil,
      "GH_TOKEN" => nil,
      "GITHUB_TOKEN" => nil
    }

    # Scripts `ssh-add`, `gh`, `git` by executable name.
    defp runner(results) do
      fn exe, _args, _opts -> Map.get(results, exe, {"", 127}) end
    end

    defp gather(publish, results, extra \\ []) do
      PublishAuth.facts(
        Keyword.merge(
          [
            repo: "/r",
            remote: "origin",
            publish_env: Map.merge(@none, publish),
            cmd: runner(results),
            socket?: fn _ -> true end,
            read_file: fn _ -> {:error, :enoent} end
          ],
          extra
        )
      )
    end

    test "agent: no socket variable or no socket file is :absent" do
      assert gather(%{}, %{}).agent == :absent

      assert gather(%{"SSH_AUTH_SOCK" => "/s"}, %{}, socket?: fn _ -> false end).agent == :absent
    end

    test "agent: ssh-add exit 0 counts keys, 1 is zero keys, 2 is unreachable" do
      pub = %{"SSH_AUTH_SOCK" => "/s"}
      assert gather(pub, %{"ssh-add" => {"a\nb\n", 0}}).agent == {:keys, 2}

      assert gather(pub, %{"ssh-add" => {"The agent has no identities.\n", 1}}).agent ==
               {:keys, 0}

      assert gather(pub, %{"ssh-add" => {"", 2}}).agent == :unreachable
    end

    test "token?: either variable counts" do
      refute gather(%{}, %{}).token?
      assert gather(%{"GH_TOKEN" => "t"}, %{}).token?
      assert gather(%{"GITHUB_TOKEN" => "t"}, %{}).token?
    end

    test "login: gh success is present; failure with hosts.yml naming github.com is keyring-only" do
      assert gather(%{}, %{"gh" => {"tok", 0}}).login == :present
      assert gather(%{}, %{"gh" => {"", 1}}).login == :absent

      keyring =
        gather(%{"GH_CONFIG_DIR" => "/gh"}, %{"gh" => {"", 1}},
          read_file: fn "/gh/hosts.yml" -> {:ok, "github.com:\n  user: me\n"} end
        )

      assert keyring.login == :keyring_only

      other =
        gather(%{"GH_CONFIG_DIR" => "/gh"}, %{"gh" => {"", 1}},
          read_file: fn _ -> {:ok, "example.com:\n  user: me\n"} end
        )

      assert other.login == :absent
    end

    test "remote_scheme from git remote get-url" do
      for {url, scheme} <- [
            {"git@github.com:o/r.git\n", :ssh},
            {"ssh://git@github.com/o/r.git\n", :ssh},
            {"https://github.com/o/r.git\n", :https},
            {"/tmp/bare.git\n", :other}
          ] do
        assert gather(%{}, %{"git" => {url, 0}}).remote_scheme == scheme
      end

      assert gather(%{}, %{"git" => {"", 128}}).remote_scheme == :other
    end

    test "a missing executable is a failed probe, not a crash" do
      facts = gather(%{"SSH_AUTH_SOCK" => "/s"}, %{})
      assert facts.agent == :unreachable
      assert facts.login == :absent
    end
  end

  describe "preflight/2" do
    test "uses the injected :publish_facts seam" do
      prev = Application.get_env(:autonomous, :publish_facts)
      on_exit(fn -> Application.put_env(:autonomous, :publish_facts, prev) end)

      Application.put_env(:autonomous, :publish_facts, facts(agent: :absent, login: :absent))

      assert {:error, [push, pr]} = PublishAuth.preflight("/r", "origin")
      assert push == {:publish_credential_missing, :push, :no_agent}
      assert pr == {:publish_credential_missing, :pr, :no_login}
    end
  end

  describe "token-only setups keep working (US4)" do
    test "a token alone satisfies assess/1 and selects the HTTPS token push" do
      only_token = facts(agent: :absent, login: :absent, token?: true)

      assert PublishAuth.assess(only_token) == :ok
      assert PublishAuth.push_mode(only_token) == :https_token
    end

    test "an HTTPS remote with a token pushes with the token, even beside an agent" do
      assert PublishAuth.push_mode(facts(remote_scheme: :https, token?: true)) == :https_token

      assert PublishAuth.push_mode(facts(remote_scheme: :https, token?: true, agent: {:keys, 2})) ==
               :https_token
    end

    test "an HTTPS remote without a token is refused as :https_remote_no_token" do
      assert PublishAuth.push_mode(facts(remote_scheme: :https)) == :unavailable

      assert PublishAuth.assess(facts(remote_scheme: :https)) ==
               {:error, [{:publish_credential_missing, :push, :https_remote_no_token}]}
    end
  end
end
