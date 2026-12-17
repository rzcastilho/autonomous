defmodule Autonomous.HarnessCatalogTest do
  # Feature 066, T009 / FR-005: the catalog accepts the shipped descriptions and refuses every
  # malformed one, naming file and field.
  use ExUnit.Case, async: true

  alias Autonomous.{HarnessCatalog, HarnessDescription}

  @claude Path.expand("../../priv/harnesses/claude.json", __DIR__)

  defp tmp_dir do
    dir = Path.join(System.tmp_dir!(), "harness_cat_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  defp write(dir, stem, map_or_text) do
    body = if is_binary(map_or_text), do: map_or_text, else: Jason.encode!(map_or_text)
    path = Path.join(dir, stem <> ".json")
    File.write!(path, body)
    path
  end

  defp variant(fun) do
    @claude |> File.read!() |> Jason.decode!() |> Map.put("name", "variant") |> fun.()
  end

  defp refused(map) do
    dir = tmp_dir()
    path = write(dir, "variant", map)
    {HarnessCatalog.read([dir]), path}
  end

  test "the shipped catalog holds claude, and the test catalog also the stub" do
    assert "claude" in HarnessCatalog.names()
    assert "stub" in HarnessCatalog.names()
    assert HarnessCatalog.default_name() == "claude"
    claude = HarnessCatalog.fetch!("claude")
    assert claude.label == "Claude Code"
    assert claude.integration.dir == ".claude/skills"
    assert HarnessDescription.invocation(claude, "plan") == "/speckit-plan"
    assert claude.models.defaults.implement == "sonnet"
    assert HarnessDescription.model_rule(claude) == "one of opus, sonnet"
  end

  test "an unknown name is :error, and fetch! raises naming the known ones" do
    assert HarnessCatalog.fetch("nope") == :error
    assert_raise ArgumentError, ~r/known: claude/, fn -> HarnessCatalog.fetch!("nope") end
  end

  test "a valid description in a directory is accepted" do
    dir = tmp_dir()
    write(dir, "variant", variant(& &1))

    assert {:ok, %{"variant" => %HarnessDescription{name: "variant"}}} =
             HarnessCatalog.read([dir])
  end

  test "model rule: accepted list, whole-string pattern, both" do
    stub = HarnessCatalog.fetch!("stub")
    assert HarnessDescription.accepts_model?(stub, "fast")
    assert HarnessDescription.accepts_model?(stub, "stub-impl-2")
    refute HarnessDescription.accepts_model?(stub, "xstub-impl")
    refute HarnessDescription.accepts_model?(stub, "stub-impl!")
    refute HarnessDescription.accepts_model?(stub, nil)
    assert HarnessDescription.model_rule(stub) == "one of fast, deep or matching stub-[a-z0-9-]+"
  end

  test "malformed JSON is refused naming the file" do
    dir = tmp_dir()
    path = write(dir, "variant", "{ not json")
    assert {:error, [msg]} = HarnessCatalog.read([dir])
    assert msg == "#{path}: is not valid JSON"
  end

  defp refusal_cases do
    [
      {"unknown top-level field", &Map.put(&1, "extra", 1), "extra: unknown field"},
      {"unknown nested field", &put_in(&1, ["integration", "extra"], "x"),
       "integration.extra: unknown field"},
      {"wrong version", &Map.put(&1, "version", 2), "version: unsupported version 2"},
      {"missing version", &Map.delete(&1, "version"), "version: is required"},
      {"name not the file stem", &Map.put(&1, "name", "other"), "name: must equal the file stem"},
      {"reserved name", &Map.put(&1, "name", "default"), "is reserved as a route key"},
      {"invocation without {command}", &Map.put(&1, "invocation", "/speckit"),
       "invocation: must contain {command} exactly once"},
      {"invocation with two {command}", &Map.put(&1, "invocation", "{command}{command}"),
       "invocation: must contain {command} exactly once"},
      {"unknown provider", &Map.put(&1, "provider", "nope"),
       "provider: \"nope\" is not a known provider"},
      {"absolute integration dir", &put_in(&1, ["integration", "dir"], "/abs"),
       "integration.dir: must be a relative path"},
      {"default not accepted by its own harness",
       &put_in(&1, ["models", "defaults", "plan"], "haiku"),
       "models.defaults.plan: \"haiku\" is not accepted by its own harness (one of opus, sonnet)"},
      {"missing default key",
       &update_in(&1, ["models", "defaults"], fn d -> Map.delete(d, "init") end),
       "models.defaults.init: is required"},
      {"extra default key (remediation is not a default)",
       &put_in(&1, ["models", "defaults", "remediation"], "opus"),
       "models.defaults.remediation: unknown key"},
      {"look-around pattern", &put_in(&1, ["models", "pattern"], "(?=x).*"),
       "models.pattern: only the regex subset"},
      {"backreference pattern", &put_in(&1, ["models", "pattern"], "(a)\\1"),
       "models.pattern: only the regex subset"},
      {"no way to accept a model",
       &update_in(&1, ["models"], fn m -> %{m | "accepted" => []} end),
       "models: needs a non-empty accepted list or a pattern"},
      {"resolve_env without {ALIAS}", &put_in(&1, ["models", "resolve_env"], "FIXED"),
       "models.resolve_env: must contain {ALIAS}"},
      {"unknown approval", &Map.put(&1, "approval", "yolo"), "approval: \"yolo\" is not one of"},
      {"unknown check", &Map.put(&1, "checks", ["nope"]), "checks: \"nope\" is not one of"},
      {"non-string prompt term", &put_in(&1, ["prompt_terms", "tool:Read"], 1),
       "prompt_terms: must map strings to strings"}
    ]
  end

  test "refuses each malformed description, naming file and field" do
    for {label, fun, expect} <- refusal_cases() do
      {result, path} = refused(variant(fun))
      assert {:error, violations} = result, label

      assert Enum.any?(violations, &(String.starts_with?(&1, path) and &1 =~ expect)),
             "#{label}: #{inspect(violations)}"
    end
  end

  test "a name present in two directories is refused" do
    a = tmp_dir()
    b = tmp_dir()
    write(a, "variant", variant(& &1))
    write(b, "variant", variant(& &1))
    assert {:error, [msg]} = HarnessCatalog.read([a, b])
    assert msg =~ "variant: name: present in more than one file"
  end

  test "every violation is collected, not only the first" do
    {result, _} = refused(variant(&(&1 |> Map.put("extra", 1) |> Map.put("version", 9))))
    assert {:error, [_, _ | _]} = result
  end

  describe "the bugfix fields (070)" do
    test "skill_dir/2 substitutes the command; claude and stub both declare it" do
      for name <- ["claude", "stub"] do
        desc = HarnessCatalog.fetch!(name)
        assert HarnessDescription.skill_dir(desc, "bug-assess") == "speckit-bug-assess"
      end

      claude = HarnessCatalog.fetch!("claude")
      assert HarnessDescription.invocation(claude, "bug-fix") == "/speckit-bug-fix"
    end

    test "every description names a model for each bugfix phase" do
      claude = HarnessCatalog.fetch!("claude")

      assert Map.take(claude.models.defaults, [:assess, :review, :fix, :test]) ==
               %{assess: "opus", review: "opus", fix: "sonnet", test: "sonnet"}
    end

    test "a description without a usable skill_dir is refused, naming the field" do
      for bad <- [nil, "speckit", "/abs/{command}", "../{command}", 1] do
        map =
          variant(fn m ->
            if bad, do: Map.put(m, "skill_dir", bad), else: Map.delete(m, "skill_dir")
          end)

        {{:error, violations}, _path} = refused(map)
        assert Enum.any?(violations, &(&1 =~ "skill_dir")), inspect(bad)
      end
    end
  end
end
