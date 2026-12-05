defmodule Autonomous.CiBakeGuardTest do
  @moduledoc """
  Text guards over `docker-bake.hcl` against the `Dockerfile` (feature 049).
  Hermetic: reads files only; no Docker.
  """
  use ExUnit.Case, async: true

  @bake "docker-bake.hcl"
  @dockerfile "Dockerfile"

  setup do
    {:ok, bake: File.read!(@bake), dockerfile: File.read!(@dockerfile)}
  end

  defp stages(dockerfile) do
    for [_, stage] <- Regex.scan(~r/^FROM\s+\S+\s+AS\s+(\S+)/mi, dockerfile), do: stage
  end

  defp dockerfile_args(dockerfile) do
    for [_, name] <- Regex.scan(~r/^\s*ARG\s+([A-Z_]+)/m, dockerfile), uniq: true, do: name
  end

  defp code_lines(bake),
    do:
      bake |> String.split("\n") |> Enum.reject(&String.match?(&1, ~r/^\s*#/)) |> Enum.join("\n")

  test "published args are exactly UID and GID, both 1000 (feature 057)", %{bake: bake} do
    [_, block] = Regex.run(~r/args\s*=\s*\{(.*?)\}/s, bake)
    args = for [_, k, v] <- Regex.scan(~r/^\s*([A-Z_]+)\s*=\s*"([^"]*)"/m, block), do: {k, v}
    assert Enum.sort(args) == [{"GID", "1000"}, {"UID", "1000"}]
  end

  test "never sets capability, apt or pin arguments; no variants label", %{bake: bake} do
    # Comments may name them; only code counts.
    code = code_lines(bake)

    for k <-
          ~w(WITH_WEB WITH_DESKTOP WITH_DOCKER WITH_ANDROID WITH_AGENT_ROOT EXTRA_APT_PACKAGES
             PLAYWRIGHT_VERSION DOCKER_VERSION dev.autonomous.variants) do
      refute code =~ k, "bake mentions #{k}"
    end
  end

  test "defines targets dev, release, engine and group ci", %{bake: bake} do
    for t <- ~w(dev release engine) do
      assert bake =~ ~r/^target\s+"#{t}"\s*\{/m, "no target #{t}"
    end

    assert bake =~ ~r/^group\s+"ci"\s*\{/m
    assert bake =~ ~r/targets\s*=\s*\["dev",\s*"release",\s*"engine"\]/
  end

  test "each target value is a Dockerfile stage", %{bake: bake, dockerfile: dockerfile} do
    known = stages(dockerfile)
    values = for [_, v] <- Regex.scan(~r/^\s*target\s*=\s*"([^"]+)"/m, bake), do: v
    assert Enum.sort(values) == ~w(dev engine release)

    for v <- values do
      assert v in known, "target #{v} is not a Dockerfile stage (#{inspect(known)})"
    end
  end

  test "every build arg appears as ARG in the Dockerfile", %{bake: bake, dockerfile: dockerfile} do
    [_, block] = Regex.run(~r/args\s*=\s*\{(.*?)\}/s, bake)
    names = for [_, n] <- Regex.scan(~r/^\s*([A-Z_]+)\s*=/m, block), do: n
    assert names != []
    known = dockerfile_args(dockerfile)

    for n <- names do
      assert n in known, "bake arg #{n} is not an ARG in the Dockerfile"
    end
  end

  test "labels carry the OCI and dev.autonomous keys", %{bake: bake} do
    for key <-
          ~w(org.opencontainers.image.version org.opencontainers.image.revision
             org.opencontainers.image.source org.opencontainers.image.created
             dev.autonomous.uid dev.autonomous.gid dev.autonomous.identity) do
      assert bake =~ ~s("#{key}"), "label #{key} missing"
    end
  end

  test "published targets declare identity=any, keep uid/gid labels at 1000, add no root user",
       %{bake: bake, dockerfile: dockerfile} do
    # Feature 050 (contracts/image-identity.md "Labels").
    assert bake =~ ~r/^\s*"dev\.autonomous\.identity"\s*=\s*"any"/m
    assert bake =~ ~r/^\s*"dev\.autonomous\.uid"\s*=\s*"1000"/m
    assert bake =~ ~r/^\s*"dev\.autonomous\.gid"\s*=\s*"1000"/m

    # The last USER of the release and dev stages is the unprivileged account (the dev
    # stage switches to root transiently for a chown, then back).
    for stage <- ~w(release dev) do
      users =
        for [_, u] <- Regex.scan(~r/^\s*USER\s+(\S+)/m, stage_body(dockerfile, stage)), do: u

      assert List.last(users) == "autonomous", "#{stage} stage does not end as USER autonomous"
    end

    refute bake =~ ~r/^\s*user\s*=/m
  end

  # Feature 064: the capability stages and their flags are gone from the base image.
  describe "minimal base stage chain (feature 064)" do
    test "no capability stage, flag or ARG remains", %{dockerfile: dockerfile} do
      for stage <- ~w(base-pre cap-web-0 cap-web-1 desktop-stage cap-android-0 cap-android-1) do
        refute stage in stages(dockerfile), "stage #{stage} still exists"
      end

      refute dockerfile =~ ~r/^\s*ARG\s+WITH_/m
    end

    test "the published base builds no web layer in (feature 057)", %{bake: bake} do
      refute code_lines(bake) =~ "WITH_WEB"
    end

    test "every later stage still builds on base; the emulator wrapper stays in base",
         %{dockerfile: dockerfile} do
      assert dockerfile =~ ~r/^FROM base AS toolchain$/m
      assert dockerfile =~ ~r/^FROM base AS release$/m
      assert dockerfile =~ ~r/^FROM toolchain AS dev$/m
      assert dockerfile =~ ~r/^FROM toolchain AS build$/m
      assert stage_body(dockerfile, "base") =~ "COPY --chmod=0755 scripts/android-emulator"
    end
  end

  # Text of one Dockerfile stage (from its FROM line to the next FROM).
  defp stage_body(dockerfile, stage) do
    [_, body] =
      Regex.run(~r/^FROM\s+\S+\s+AS\s+#{stage}[ \t]*$(.*?)(?=^FROM\s|\z)/ms, dockerfile)

    body
  end
end
