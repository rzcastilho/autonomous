defmodule Autonomous.CapabilityRecipesTest do
  @moduledoc """
  Feature 055: the capability registry (`scripts/capabilities.py`) and the recipe scripts
  (`scripts/capabilities/*.sh`) agree with each other; the docker pin equals the
  Dockerfile's engine-stage pin (feature 064).
  """
  use ExUnit.Case, async: true

  @scripts Path.expand("../../scripts", __DIR__)
  @recipes Path.join(@scripts, "capabilities")
  @dockerfile Path.expand("../../Dockerfile", __DIR__)

  # Variables a recipe may read without declaring them: the shell's own.
  @ambient ~w(HOME PATH HOSTNAME PWD USER)

  defp registry do
    code = """
    import importlib.util, json, sys
    spec = importlib.util.spec_from_file_location("capabilities", sys.argv[1])
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    print(json.dumps([{"name": r.name, "script": r.script, "params": r.params,
                       "variables": [v for v, _ in r.variables]} for r in m.REGISTRY]))
    """

    {out, 0} =
      System.cmd("python3", ["-I", "-c", code, Path.join(@scripts, "capabilities.py")],
        env: [{"PYTHONDONTWRITEBYTECODE", "1"}]
      )

    Jason.decode!(out)
  end

  defp script(row), do: File.read!(Path.join(@recipes, row["script"]))

  # `NAME=value` at the start of a line.
  defp assignments(text) do
    ~r/^([A-Z][A-Z0-9_]*)=(.*)$/m
    |> Regex.scan(text)
    |> Map.new(fn [_, name, value] -> {name, unquote_value(value)} end)
  end

  defp unquote_value(value), do: value |> String.trim() |> String.trim("\"")

  defp references(text) do
    text = Regex.replace(~r/^\s*#.*$/m, text, "")

    ~r/\$\{?([A-Z][A-Z0-9_]*)/
    |> Regex.scan(text)
    |> Enum.map(fn [_, name] -> name end)
    |> MapSet.new()
  end

  test "registry rows and recipe scripts correspond one to one" do
    names = Enum.map(registry(), & &1["script"])
    files = @recipes |> File.ls!() |> Enum.filter(&String.ends_with?(&1, ".sh")) |> Enum.sort()

    assert Enum.sort(names) == files
    assert Enum.all?(registry(), &(&1["script"] == &1["name"] <> ".sh"))
  end

  # Feature 064 (FR-015b): the docker client pin lives in the recipe; the Dockerfile keeps
  # one `ARG DOCKER_VERSION` for the engine stage's base tag. They must stay equal.
  test "the Dockerfile DOCKER_VERSION equals the docker recipe's DOCKER_VERSION" do
    assert [_, engine] = Regex.run(~r/^ARG DOCKER_VERSION=(\S+)$/m, File.read!(@dockerfile))

    docker = registry() |> Enum.find(&(&1["name"] == "docker")) |> script() |> assignments()

    assert docker["DOCKER_VERSION"] == engine,
           "docker.sh pins DOCKER_VERSION=#{docker["DOCKER_VERSION"]} but Dockerfile ARG DOCKER_VERSION is #{engine}"
  end

  test "the Dockerfile carries no other recipe pin" do
    dockerfile = File.read!(@dockerfile)

    for name <-
          ~w(ANDROID_CMDLINE_TOOLS ANDROID_SYSTEM_IMAGE ANDROID_PLATFORM COMPOSE_VERSION BUILDX_VERSION PLAYWRIGHT_VERSION) do
      refute dockerfile =~ ~r/^ARG #{name}\b/m, "Dockerfile still declares ARG #{name}"
    end
  end

  test "no two recipes set the same variable" do
    set =
      for row <- registry(),
          var <- row["variables"] ++ Map.keys(assignments(script(row))),
          do: {var, row["name"]}

    duplicates =
      set
      |> Enum.uniq()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.filter(fn {_var, recipes} -> length(recipes) > 1 end)

    assert duplicates == []
  end

  test "a recipe reads only its parameter, its image variables, its own assignments and the shell's" do
    for row <- registry() do
      text = script(row)

      allowed =
        MapSet.new(
          Map.values(row["params"]) ++
            row["variables"] ++ Map.keys(assignments(text)) ++ @ambient
        )

      # Shell variables a script assigns itself (loops, locals) are lower-case; only
      # upper-case reads are checked here.
      unexpected = references(text) |> MapSet.difference(allowed) |> MapSet.to_list()

      assert unexpected == [],
             "#{row["script"]} reads undeclared variable(s): #{inspect(unexpected)}"
    end
  end
end
