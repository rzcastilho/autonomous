defmodule Autonomous.CiRegistryPyTest do
  @moduledoc "Tests for `scripts/ci/registry.py` pure subcommands (feature 049)."
  use ExUnit.Case, async: true

  @script Path.expand("../../scripts/ci/registry.py", __DIR__)
  @sha String.duplicate("ab", 20)
  @now "2026-11-09T12:00:00Z"

  setup do
    base = Path.join(System.tmp_dir!(), "registry_py_#{System.unique_integer([:positive])}")
    File.mkdir_p!(base)
    on_exit(fn -> File.rm_rf!(base) end)
    {:ok, base: base}
  end

  defp registry(args), do: System.cmd("python3", ["-I", @script | args], stderr_to_stdout: true)

  defp write!(ctx, name, text) do
    path = Path.join(ctx.base, name)
    File.write!(path, text)
    path
  end

  describe "version" do
    test "returns the single X.Y.Z literal", ctx do
      mix =
        write!(
          ctx,
          "mix.exs",
          ~s|def project do\n  [\n    app: :x,\n    version: "1.4.2",\n  ]\nend\n|
        )

      assert {"1.4.2\n", 0} = registry(["version", "--mix", mix])
    end

    test "exit 1 for zero literals", ctx do
      mix = write!(ctx, "mix.exs", "def project, do: [app: :x]\n")
      assert {out, 1} = registry(["version", "--mix", mix])
      assert out =~ "exactly one"
    end

    test "exit 1 for two literals", ctx do
      mix = write!(ctx, "mix.exs", ~s|version: "1.0.0"\n  version: "2.0.0"\n|)
      assert {_, 1} = registry(["version", "--mix", mix])
    end

    test "exit 1 when the literal is not X.Y.Z", ctx do
      mix = write!(ctx, "mix.exs", ~s|version: "1.0.0-dev"\n|)
      assert {_, 1} = registry(["version", "--mix", mix])
    end

    test "the repository's own mix.exs has exactly one literal" do
      assert {out, 0} = registry(["version", "--mix", Path.expand("../../mix.exs", __DIR__)])
      assert out =~ ~r/^\d+\.\d+\.\d+\n$/
    end
  end

  describe "tags" do
    test "edge" do
      assert {out, 0} = registry(["tags", "--kind", "edge", "--sha", @sha])
      assert %{"immutable" => ["sha-abababababab"], "moving" => "edge"} = Jason.decode!(out)
    end

    test "version" do
      args = ["tags", "--kind", "version", "--sha", @sha, "--version", "1.2.3"]
      assert {out, 0} = registry(args)

      assert %{"immutable" => ["1.2.3", "sha-abababababab"], "moving" => "latest"} =
               Jason.decode!(out)
    end

    test "exit 2 on bad arguments" do
      assert {_, 2} = registry(["tags", "--kind", "edge", "--sha", "abc"])
      assert {_, 2} = registry(["tags", "--kind", "edge", "--sha", String.upcase(@sha)])
      assert {_, 2} = registry(["tags", "--kind", "version", "--sha", @sha])
      assert {_, 2} = registry(["tags", "--kind", "version", "--sha", @sha, "--version", "1.2"])
      assert {_, 2} = registry(["tags", "--kind", "nightly", "--sha", @sha])
    end
  end

  describe "retention (pure)" do
    defp pkg(id, created, tags),
      do: %{
        "id" => id,
        "created_at" => created,
        "metadata" => %{"container" => %{"tags" => tags}}
      }

    defp classify(ctx, versions) do
      file = write!(ctx, "versions.json", Jason.encode!(versions))

      assert {out, 0} =
               registry([
                 "retention",
                 "--versions-json",
                 file,
                 "--now",
                 @now,
                 "--max-age-days",
                 "30"
               ])

      Jason.decode!(out)
    end

    test "sha-only older than 30 days is deleted", ctx do
      result = classify(ctx, [pkg(1, "2026-10-01T00:00:00Z", ["sha-0123456789ab"])])
      assert result == %{"delete" => [1], "keep" => []}
    end

    test "sha-only younger than 30 days is kept as young", ctx do
      result = classify(ctx, [pkg(2, "2026-11-01T00:00:00Z", ["sha-0123456789ab"])])
      assert result == %{"delete" => [], "keep" => [%{"id" => 2, "reason" => "young"}]}
    end

    test "any version, edge or latest tag protects the version", ctx do
      old = "2026-01-01T00:00:00Z"

      result =
        classify(ctx, [
          pkg(3, old, ["sha-0123456789ab", "1.2.3"]),
          pkg(4, old, ["sha-0123456789ab", "edge"]),
          pkg(5, old, ["latest"]),
          pkg(6, old, ["1.0.0"])
        ])

      assert result["delete"] == []
      assert Enum.all?(result["keep"], &(&1["reason"] == "protected"))
      assert Enum.map(result["keep"], & &1["id"]) == [3, 4, 5, 6]
    end

    test "a tag that is not exactly sha-<12 hex> protects the version", ctx do
      old = "2026-01-01T00:00:00Z"

      result =
        classify(ctx, [
          pkg(7, old, ["sha-0123456789abc"]),
          pkg(8, old, ["sha-0123456789AB"]),
          pkg(9, old, ["sha-short"])
        ])

      assert result["delete"] == []
      assert Enum.all?(result["keep"], &(&1["reason"] == "protected"))
    end

    test "empty tags are kept as untagged", ctx do
      old = "2026-01-01T00:00:00Z"

      result =
        classify(ctx, [
          pkg(10, old, []),
          %{"id" => 11, "created_at" => old, "metadata" => %{"container" => %{}}},
          %{"id" => 12, "created_at" => old}
        ])

      assert result["delete"] == []
      assert Enum.all?(result["keep"], &(&1["reason"] == "untagged"))
      assert length(result["keep"]) == 3
    end

    test "age exactly 30 days is kept; one second more is deleted", ctx do
      result =
        classify(ctx, [
          pkg(13, "2026-10-10T12:00:00Z", ["sha-0123456789ab"]),
          pkg(14, "2026-10-10T11:59:59Z", ["sha-0123456789ab"])
        ])

      assert result["delete"] == [14]
      assert result["keep"] == [%{"id" => 13, "reason" => "young"}]
    end

    test "unreadable input is a usage error", ctx do
      assert {_, 2} =
               registry([
                 "retention",
                 "--versions-json",
                 Path.join(ctx.base, "missing.json"),
                 "--now",
                 @now,
                 "--max-age-days",
                 "30"
               ])

      file = write!(ctx, "v.json", "[]")
      assert {_, 2} = registry(["retention", "--versions-json", file, "--max-age-days", "30"])
    end
  end

  test "an unknown subcommand is a usage error" do
    assert {_, 2} = registry(["bogus"])
  end
end
