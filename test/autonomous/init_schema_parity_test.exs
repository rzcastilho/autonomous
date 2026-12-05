defmodule Autonomous.InitSchemaParityTest do
  @moduledoc """
  Feature 061 (FR-007, T044): `priv/prompts/init_schema.md` names every key the host validator
  (`scripts/target_file.py`) and the capability registry accept, so the schema the agent reads
  cannot drift from the grammar that gates its file. `init` is not a routed phase (R12).
  """
  use ExUnit.Case, async: true
  use Autonomous.TargetFileCase

  @root Path.expand("..", __DIR__) |> Path.dirname()
  @constants ~w(TOP_KEYS IMAGE_KEYS MANAGER_KEYS REGISTRY_KEYS RUN_KEYS RUN_ANALYZE RUN_CLARIFY
                RUN_LIMITS RUN_PHASES)

  @script """
  import json, sys
  sys.path.insert(0, sys.argv[1])
  import target_file, capabilities
  out = {n: list(getattr(target_file, n)) for n in sys.argv[2:]}
  out["capabilities.NAMES"] = list(capabilities.NAMES)
  print(json.dumps(out))
  """

  setup_all do
    {out, 0} =
      System.cmd("python3", ["-I", "-c", @script, Path.join(@root, "scripts") | @constants],
        env: [{"PYTHONDONTWRITEBYTECODE", "1"}]
      )

    schema = File.read!(Path.join(@root, "priv/prompts/init_schema.md"))
    %{constants: Jason.decode!(out), schema: schema}
  end

  for name <- @constants ++ ["capabilities.NAMES"] do
    test "every name in #{name} appears in init_schema.md", %{constants: c, schema: schema} do
      names = Map.fetch!(c, unquote(name))
      assert names != []

      for n <- names do
        assert schema =~ n, "#{unquote(name)} entry #{inspect(n)} is missing from init_schema.md"
      end
    end
  end

  test "init is not a routed phase on the host side", %{constants: c} do
    refute "init" in c["RUN_PHASES"]
  end

  test "the routed phases init_schema.md lists equal RUN_PHASES (so never init)", %{
    constants: c,
    schema: schema
  } do
    [_, list] = Regex.run(~r/routed phases only:(.*?)\.\n/s, schema)
    listed = ~r/`([a-z]+)`/ |> Regex.scan(list) |> Enum.map(&List.last/1)
    assert listed == c["RUN_PHASES"]
  end

  describe "the examples the agent copies" do
    test "no example places a toolchain under /root (check 3 would fail the build)", %{
      schema: schema
    } do
      refute schema =~ "/root/"
    end

    test "every toml example validates as a file", %{repo: repo, schema: schema} do
      blocks = Regex.scan(~r/```toml\n(.*?)```/s, schema) |> Enum.map(&List.last/1)
      assert length(blocks) >= 6
      File.write!(Path.join(repo, "mise.toml"), "[tools]\n")

      for block <- blocks do
        # A key-only fragment (the `setup` example) belongs to `[image]`.
        block = String.replace(block, ~r/^ {2}/m, "")
        block = if block =~ ~r/^\[|^version/m, do: block, else: "[image]\n" <> block
        body = if block =~ ~r/^version/, do: block, else: "version = 1\n\n" <> block
        write_target_file(repo, body)
        {status, out} = run_target_file(repo)
        assert status == 0, "example fails validation:\n#{block}\n#{out}"
      end
    end
  end
end
