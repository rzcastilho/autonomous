defmodule Autonomous.PublishAuthComposeGuardTest do
  # Mechanical guard for the feature 048 credential boundary (FR-002, FR-011): the
  # forwarded SSH agent socket is mounted into the agent services only — never the
  # engine sidecar — and no key material or ~/.ssh path is ever mounted.
  # Text-level on purpose, like ContainerEngineGuardTest: no YAML parser dependency.
  use ExUnit.Case, async: true

  @root Path.expand("../..", __DIR__)
  @agents ~w(dev console release)

  defp read(path), do: File.read!(Path.join(@root, path))

  defp strip_comments(text) do
    text
    |> String.split("\n")
    |> Enum.map(&Regex.replace(~r/(^|\s)#.*$/, &1, ""))
    |> Enum.join("\n")
  end

  defp service_names(text) do
    ~r/^  ([A-Za-z0-9_-]+):/m
    |> Regex.scan(text |> strip_comments() |> services_section())
    |> Enum.map(fn [_, name] -> name end)
  end

  defp services_section(text) do
    text |> String.split("\nservices:\n", parts: 2) |> List.last()
  end

  describe "compose.ssh-agent.yaml" do
    setup do: %{text: strip_comments(read("compose.ssh-agent.yaml"))}

    test "names only the agent services, never the engine", %{text: text} do
      assert Enum.sort(service_names(text)) == Enum.sort(@agents)
      refute text =~ "engine"
    end

    test "mounts only the agent socket", %{text: text} do
      mounts = Regex.scan(~r/"([^"]*:[^"]*)"/, text) |> Enum.map(fn [_, m] -> m end)

      assert mounts != []

      for mount <- mounts do
        assert mount == "${AUTONOMOUS_SSH_AGENT_SOCK}:/run/autonomous/ssh-agent.sock"
      end
    end

    test "mounts no ssh key material", %{text: text} do
      refute text =~ ".ssh"
      refute text =~ ~r/id_(rsa|ed25519|ecdsa|dsa)/
      refute text =~ ~r/\.pem|PRIVATE KEY/
    end
  end

  describe "compose.gh-login.yaml" do
    setup do: %{text: strip_comments(read("compose.gh-login.yaml"))}

    test "names only the agent services, never the engine", %{text: text} do
      assert Enum.sort(service_names(text)) == Enum.sort(@agents)
      refute text =~ "engine"
    end

    test "mounts only the host gh config, read-only", %{text: text} do
      mounts = Regex.scan(~r/"([^"]*:[^"]*)"/, text) |> Enum.map(fn [_, m] -> m end)

      assert mounts != []

      for mount <- mounts do
        assert mount == "${AUTONOMOUS_GH_CONFIG_DIR}:/run/autonomous/gh:ro"
        assert String.ends_with?(mount, ":ro")
      end
    end
  end

  test "compose.yaml x-instance environment sets neither SSH_AUTH_SOCK nor GH_CONFIG_DIR" do
    text = strip_comments(read("compose.yaml"))
    refute text =~ "SSH_AUTH_SOCK"
    refute text =~ "GH_CONFIG_DIR"
  end

  test "no other compose file or the Dockerfile mounts the ssh directory" do
    for file <-
          Path.wildcard(Path.join(@root, "compose*.yaml")) ++ [Path.join(@root, "Dockerfile")] do
      body = file |> File.read!() |> strip_comments()
      refute body =~ ~r{[~$]\{?HOME\}?/\.ssh|~/\.ssh}, "#{Path.basename(file)} references ~/.ssh"
    end
  end
end
