defmodule Autonomous.RetiredBuildFlagsGuardTest do
  @moduledoc """
  Feature 064 text guards: the base image recipe carries no capability block, extra-package
  block, capability ARG/ENV or package record; `compose.yaml` interpolates none of the removed
  build inputs. Hermetic: reads files only.
  """
  use ExUnit.Case, async: true

  @dockerfile File.read!(Path.expand("../../Dockerfile", __DIR__))
  @compose File.read!(Path.expand("../../compose.yaml", __DIR__))

  @removed_stages ~w(base-pre cap-web-0 cap-web-1 desktop-stage cap-android-0 cap-android-1)

  defp arg_names(text),
    do: for([_, name] <- Regex.scan(~r/^\s*ARG\s+([A-Z][A-Z0-9_]*)/m, text), do: name)

  defp stage_names(text),
    do: for([_, name] <- Regex.scan(~r/^FROM\s+\S+\s+AS\s+(\S+)/m, text), do: name)

  defp stage_body(dockerfile, stage) do
    [_, body] =
      Regex.run(~r/^FROM\s+\S+\s+AS\s+#{stage}[ \t]*$(.*?)(?=^FROM\s|\z)/ms, dockerfile)

    body
  end

  test "the Dockerfile declares none of the removed build arguments" do
    names = arg_names(@dockerfile)

    for name <- names do
      refute name in ~w(PLAYWRIGHT_VERSION COMPOSE_VERSION BUILDX_VERSION EXTRA_APT_PACKAGES),
             "Dockerfile still declares ARG #{name}"

      refute String.starts_with?(name, "WITH_"), "Dockerfile still declares ARG #{name}"
      refute String.starts_with?(name, "ANDROID_"), "Dockerfile still declares ARG #{name}"
    end
  end

  test "exactly one ARG DOCKER_VERSION, with a default, before the first FROM" do
    assert [_] = Regex.scan(~r/^ARG DOCKER_VERSION\b/m, @dockerfile)
    assert [_, _version] = Regex.run(~r/^ARG DOCKER_VERSION=(\S+)$/m, @dockerfile)

    {at, _} = :binary.match(@dockerfile, "ARG DOCKER_VERSION=")
    {first_from, _} = :binary.match(@dockerfile, "\nFROM ")
    assert at < first_from
  end

  test "the removed stages are gone and the kept ones are named as before" do
    stages = stage_names(@dockerfile)
    for stage <- @removed_stages, do: refute(stage in stages, "stage #{stage} exists")
    assert stages == ~w(base toolchain dev build release engine)
  end

  # CLAUDE_CODE_EXECUTABLE points the ACP adapter at the pinned CLI (acp_adapter_pin_test).
  test "base sets only the allowed ENV variables" do
    base = stage_body(@dockerfile, "base")

    env_vars =
      for [_, block] <- Regex.scan(~r/^ENV\s+((?:[^\n]*\\\n)*[^\n]*)/m, base),
          [_, name] <- Regex.scan(~r/(?:^|\s)([A-Z][A-Z0-9_]*)=/, block),
          do: name

    assert Enum.sort(env_vars) ==
             Enum.sort(
               ~w(DEBIAN_FRONTEND AUTONOMOUS_CONTAINER AUTONOMOUS_CONSOLE_IP LANG CLAUDE_CODE_EXECUTABLE)
             )

    refute base =~ ~r/PLAYWRIGHT_|NODE_PATH|ANDROID_/
  end

  test "base writes no extra-package or container-engine record" do
    refute @dockerfile =~ "/etc/autonomous/apt-packages"
    refute @dockerfile =~ "/etc/autonomous/container-engine"
    assert @dockerfile =~ "/etc/autonomous/base-apt-packages"
  end

  test "compose.yaml interpolates none of the removed build inputs" do
    for name <-
          ~w(WITH_WEB WITH_DESKTOP WITH_ANDROID WITH_DOCKER EXTRA_APT_PACKAGES PLAYWRIGHT_VERSION) do
      refute @compose =~ name, "compose.yaml still mentions #{name}"
    end
  end
end
