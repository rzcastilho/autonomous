defmodule Autonomous.HarnessCatalogParityTest do
  # Feature 066, T009 / FR-004: the Python reader (host, before any container) and the Elixir
  # catalog accept and refuse the same description files, and apply the same model rule.
  use ExUnit.Case, async: true

  alias Autonomous.{HarnessCatalog, HarnessDescription}

  @script Path.expand("../../scripts/target_file.py", __DIR__)
  @claude Path.expand("../../priv/harnesses/claude.json", __DIR__)

  defp base, do: @claude |> File.read!() |> Jason.decode!() |> Map.put("name", "variant")

  defp cases do
    [
      {"valid", & &1, true},
      {"valid pattern", &put_in(&1, ["models", "pattern"], "x-[a-z]+|y"), true},
      {"valid with login none", &put_in(&1, ["credentials", "login_files"], []), true},
      {"unknown field", &Map.put(&1, "extra", true), false},
      {"unknown nested field", &put_in(&1, ["tools", "extra"], "x"), false},
      {"version 2", &Map.put(&1, "version", 2), false},
      {"no version", &Map.delete(&1, "version"), false},
      {"name != stem", &Map.put(&1, "name", "other"), false},
      {"name reserved", &Map.put(&1, "name", "default"), false},
      {"name bad shape", &Map.put(&1, "name", "Bad-Name"), false},
      {"invocation without placeholder", &Map.put(&1, "invocation", "/x"), false},
      {"absolute integration dir", &put_in(&1, ["integration", "dir"], "/abs"), false},
      {"parent integration dir", &put_in(&1, ["integration", "dir"], "../x"), false},
      {"absolute login file", &put_in(&1, ["credentials", "login_files"], ["/etc/x"]), false},
      {"default outside rule", &put_in(&1, ["models", "defaults", "plan"], "haiku"), false},
      {"missing default",
       &update_in(&1, ["models", "defaults"], fn d -> Map.delete(d, "init") end), false},
      {"extra default", &put_in(&1, ["models", "defaults", "remediation"], "opus"), false},
      {"look-around", &put_in(&1, ["models", "pattern"], "(?=a)a"), false},
      {"named group", &put_in(&1, ["models", "pattern"], "(?<n>a)"), false},
      {"backreference", &put_in(&1, ["models", "pattern"], "(a)\\1"), false},
      {"unsupported escape", &put_in(&1, ["models", "pattern"], "\\x41"), false},
      {"invalid regex", &put_in(&1, ["models", "pattern"], "(a"), false},
      {"no accepted and no pattern",
       &update_in(&1, ["models"], fn m -> %{m | "accepted" => []} end), false},
      {"resolve_env without alias", &put_in(&1, ["models", "resolve_env"], "FIXED"), false},
      {"unknown approval", &Map.put(&1, "approval", "yolo"), false},
      {"unknown check", &Map.put(&1, "checks", ["other"]), false},
      {"prompt term not a string", &put_in(&1, ["prompt_terms", "tool:Read"], 1), false},
      {"meta_key empty", &put_in(&1, ["tools", "meta_key"], ""), false},
      {"label missing", &Map.delete(&1, "label"), false},
      {"skill_dir missing", &Map.delete(&1, "skill_dir"), false},
      {"skill_dir without placeholder", &Map.put(&1, "skill_dir", "speckit"), false},
      {"skill_dir twice", &Map.put(&1, "skill_dir", "{command}-{command}"), false},
      {"skill_dir absolute", &Map.put(&1, "skill_dir", "/x/{command}"), false},
      {"skill_dir parent", &Map.put(&1, "skill_dir", "../{command}"), false},
      {"skill_dir not a string", &Map.put(&1, "skill_dir", 1), false},
      {"missing bugfix default",
       &update_in(&1, ["models", "defaults"], fn d -> Map.delete(d, "assess") end), false}
    ]
  end

  defp tmp_dir do
    dir = Path.join(System.tmp_dir!(), "harness_parity_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  defp python_problems(dir) do
    code = """
    import importlib.util, json, sys
    spec = importlib.util.spec_from_file_location("tf", sys.argv[1])
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    found, problems = m.load_harnesses()
    print(json.dumps(sorted(found)))
    print(json.dumps(problems))
    """

    {out, 0} =
      System.cmd("python3", ["-I", "-c", code, @script],
        env: [{"PYTHONDONTWRITEBYTECODE", "1"}, {"AUTONOMOUS_HARNESS_DIRS", dir}]
      )

    [names, problems] = out |> String.trim() |> String.split("\n", parts: 2)
    {Jason.decode!(names), Jason.decode!(problems)}
  end

  test "both readers accept and refuse the same description files" do
    for {label, fun, valid?} <- cases() do
      dir = tmp_dir()
      File.write!(Path.join(dir, "variant.json"), Jason.encode!(fun.(base())))

      elixir_ok? = match?({:ok, %{"variant" => _}}, HarnessCatalog.read([dir]))
      {names, problems} = python_problems(dir)
      python_ok? = "variant" in names and Enum.all?(problems, &(not String.contains?(&1, dir)))

      assert elixir_ok? == valid?, "elixir: #{label}"
      assert python_ok? == valid?, "python: #{label}"
    end
  end

  test "both readers apply the same model rule and the same reason text" do
    dir = tmp_dir()
    stub = Path.expand("../support/harnesses/stub.json", __DIR__)
    File.cp!(stub, Path.join(dir, "stub.json"))
    {:ok, %{"stub" => desc}} = HarnessCatalog.read([dir])

    code = """
    import importlib.util, json, sys
    spec = importlib.util.spec_from_file_location("tf", sys.argv[1])
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    found, _ = m.load_harnesses()
    d = found["stub"]
    models = json.loads(sys.argv[2])
    print(json.dumps([[x, m.harness_accepts(d["models"], x)] for x in models]))
    print(m.harness_rule(d["models"]))
    """

    models = ["fast", "deep", "stub-x", "stub-", "xstub-a", "stub-a_b", "STUB-a", "", "opus"]

    {out, 0} =
      System.cmd("python3", ["-I", "-c", code, @script, Jason.encode!(models)],
        env: [{"PYTHONDONTWRITEBYTECODE", "1"}, {"AUTONOMOUS_HARNESS_DIRS", dir}]
      )

    [json, rule] = String.split(String.trim(out), "\n", parts: 2)
    py = json |> Jason.decode!() |> Map.new(fn [m, ok] -> {m, ok} end)

    for m <- models do
      assert py[m] == HarnessDescription.accepts_model?(desc, m), "model #{inspect(m)}"
    end

    assert rule == HarnessDescription.model_rule(desc)
  end

  test "the shipped claude description is accepted by the Python reader" do
    {names, problems} = python_problems("")
    assert "claude" in names
    assert problems == []
  end
end
