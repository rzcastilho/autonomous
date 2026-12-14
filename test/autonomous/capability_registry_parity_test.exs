defmodule Autonomous.CapabilityRegistryParityTest do
  # Feature 067, FR-006: `scripts/capabilities.py` stays the single source of where a
  # capability lives; `Autonomous.Capability` cannot drift from it.
  use ExUnit.Case, async: true

  alias Autonomous.Capability

  @script Path.expand("../../scripts/capabilities.py", __DIR__)

  defp python(code_or_args) do
    {out, 0} =
      System.cmd("python3", ["-I" | code_or_args], env: [{"PYTHONDONTWRITEBYTECODE", "1"}])

    out
  end

  test "Autonomous.Capability equals the capability registry" do
    registry = [@script, "registry"] |> python() |> Jason.decode!()

    expected =
      Map.new(Capability.all(), fn row ->
        suffix = if row.path_suffix == [], do: nil, else: Enum.join(row.path_suffix, ":")

        {Atom.to_string(row.name),
         %{
           "variables" => Enum.map(row.variables, fn {k, v} -> [k, v] end),
           "path_suffix" => suffix
         }}
      end)

    assert registry == expected
  end

  test "the rows are in the registry's NAMES order" do
    code = """
    import importlib.util, json, sys
    spec = importlib.util.spec_from_file_location("c", sys.argv[1])
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    print(json.dumps(list(m.NAMES)))
    """

    names = ["-c", code, @script] |> python() |> Jason.decode!()
    assert names == Enum.map(Capability.all(), &Atom.to_string(&1.name))
  end
end
