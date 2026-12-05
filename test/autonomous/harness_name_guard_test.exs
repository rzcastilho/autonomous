defmodule Autonomous.HarnessNameGuardTest do
  # Feature 066, SC-003 / T010: no module branches on a harness name. The literal names appear
  # in the catalog (the built-in default) and in the host validator's one default constant,
  # nowhere else under `lib/` or `scripts/*.py`.
  use ExUnit.Case, async: true

  @root Path.expand("../..", __DIR__)
  @names ~w(claude codex gemini antigravity)
  # `"claude"`, `'claude'`, `:claude`, `:"claude"`.
  @literal Regex.compile!("(?:[\"']|:\"?)(?:#{Enum.join(@names, "|")})[\"']?(?![A-Za-z0-9_])")

  @allowed %{
    "lib/autonomous/harness_catalog.ex" => :any,
    "scripts/target_file.py" => ["DEFAULT_HARNESS = \"claude\""]
  }

  defp hits do
    files =
      Path.wildcard(Path.join(@root, "lib/**/*.ex")) ++
        Path.wildcard(Path.join(@root, "scripts/*.py"))

    for path <- files,
        rel = Path.relative_to(path, @root),
        {line, n} <- path |> File.read!() |> String.split("\n") |> Enum.with_index(1),
        not comment?(line),
        Regex.match?(@literal, line),
        not allowed?(rel, line),
        do: "#{rel}:#{n}: #{String.trim(line)}"
  end

  defp comment?(line), do: Regex.match?(~r/^\s*#/, line)

  defp allowed?(rel, line) do
    case Map.get(@allowed, rel) do
      :any -> true
      nil -> false
      lines -> Enum.any?(lines, &String.contains?(line, &1))
    end
  end

  test "no harness name literal outside the catalog and the host validator's default constant" do
    assert hits() == []
  end
end
