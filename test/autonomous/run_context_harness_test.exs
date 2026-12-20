defmodule Autonomous.RunContextHarnessTest do
  # Feature 066, T022 / FR-006, US5-5: route capture, precedence and recording.
  # async: false — mutates the harness app env the file defaults land in.
  use ExUnit.Case, async: false

  alias Autonomous.{RunContext, RunDefaults, SettingSource}

  setup do
    prev =
      for k <- [:harness_default, :harness_routes], do: {k, Application.fetch_env(:autonomous, k)}

    on_exit(fn ->
      for {k, v} <- prev do
        case v do
          {:ok, value} -> Application.put_env(:autonomous, k, value)
          :error -> Application.delete_env(:autonomous, k)
        end
      end
    end)

    Application.delete_env(:autonomous, :harness_default)
    Application.delete_env(:autonomous, :harness_routes)
    :ok
  end

  defp snapshot(run) do
    {:ok, t} = RunDefaults.decode(Jason.encode!(%{"version" => 1, "run" => run}))
    t
  end

  describe "capture/1" do
    test "nothing routed anywhere is nil, nil (the built-in default harness)" do
      ctx = RunContext.capture([])
      assert ctx.harness_default == nil
      assert ctx.harness_routes == nil
    end

    test "the file's routes (app env) are the base, a run option wins per key" do
      Application.put_env(:autonomous, :harness_default, "stub")

      Application.put_env(:autonomous, :harness_routes, %{"plan" => "stub", "implement" => "stub"})

      ctx = RunContext.capture(harness_routes: %{"implement" => "claude", "describe" => "stub"})
      assert ctx.harness_default == "stub"

      assert ctx.harness_routes == %{
               "plan" => "stub",
               "implement" => "claude",
               "describe" => "stub"
             }

      assert RunContext.capture(harness_default: "claude").harness_default == "claude"
    end
  end

  describe "to_map/1 and from_map/1" do
    test "routes round-trip" do
      ctx = %RunContext{harness_default: "stub", harness_routes: %{"plan" => "claude"}}
      map = RunContext.to_map(ctx)
      assert map["harness_default"] == "stub"
      assert map["harness_routes"] == %{"plan" => "claude"}
      assert RunContext.from_map(map) == ctx
    end

    test "a run that routes nothing records exactly the eleven pre-066 keys" do
      map = RunContext.to_map(%RunContext{})
      assert map_size(map) == 11
      refute Map.has_key?(map, "harness_default")
      refute Map.has_key?(map, "harness_routes")
    end

    test "a pre-066 record decodes to nil, nil — the built-in default harness" do
      ctx = RunContext.from_map(%{"plan_stack" => ["a"], "pr_base" => "main"})
      assert ctx.harness_default == nil
      assert ctx.harness_routes == nil
    end

    test "the recorded keys number sixteen (070 added the bugfix attempt limit, 072 two more)" do
      assert length(RunContext.keys()) == 16
      assert :harness_default in RunContext.keys()
      assert :harness_routes in RunContext.keys()
    end
  end

  describe "merge_detailed/2 — resume and continue (US5-5)" do
    test "the recorded route is kept; a file edit made after the checkpoint does not change it" do
      recorded = %RunContext{harness_routes: %{"implement" => "stub"}}

      # the file now says claude for implement — a resume reads the record, not the file
      Application.put_env(:autonomous, :harness_routes, %{"implement" => "claude"})

      {merged, _fell_back, taken} = RunContext.merge_detailed([], recorded)
      assert merged[:harness_routes] == %{"implement" => "stub"}
      assert :harness_routes in taken
      assert RunContext.capture(merged).harness_routes == %{"implement" => "stub"}
    end

    test "a resume run option overrides the key it names and keeps the other recorded routes" do
      recorded = %RunContext{
        harness_default: "stub",
        harness_routes: %{"implement" => "stub", "plan" => "stub"}
      }

      {merged, _fell_back, _taken} =
        RunContext.merge_detailed([harness_routes: %{"implement" => "claude"}], recorded)

      assert merged[:harness_default] == "stub"
      assert merged[:harness_routes] == %{"implement" => "claude", "plan" => "stub"}
    end

    test "no record and no option: harness_routes falls back (to the file)" do
      {merged, fell_back, taken} = RunContext.merge_detailed([], %RunContext{})
      refute Keyword.has_key?(merged, :harness_routes)
      assert :harness_routes in fell_back
      refute :harness_routes in taken
    end
  end

  describe "sources — run.harness.<key> (SettingSource.capture_sources/3)" do
    test "a run that routes nothing records no harness source" do
      sources = SettingSource.capture_sources([], nil, [])
      refute Enum.any?(Map.keys(sources), &String.starts_with?(&1, "run.harness."))
    end

    test "run option beats file; a key only the file declares is file; default has its own entry" do
      snap = snapshot(%{"harness" => %{"default" => "stub", "plan" => "stub", "tasks" => "stub"}})

      sources =
        SettingSource.capture_sources(
          [harness_default: "claude", harness_routes: %{"plan" => "claude"}],
          snap,
          []
        )

      assert sources["run.harness.default"] == "run_option"
      assert sources["run.harness.plan"] == "run_option"
      assert sources["run.harness.tasks"] == "file"
    end

    test "the file alone is file; a recorded route reads recorded" do
      snap = snapshot(%{"harness" => %{"default" => "stub"}})
      assert SettingSource.capture_sources([], snap, [])["run.harness.default"] == "file"

      sources =
        SettingSource.capture_sources([harness_routes: %{"plan" => "stub"}], nil, [
          :harness_routes,
          :harness_default
        ])

      assert sources["run.harness.plan"] == "recorded"
      assert sources["run.harness.default"] == "recorded"
    end
  end

  describe "RunDefaults [run.harness]" do
    test "decodes default and per-key routes; app_env carries them" do
      snap = snapshot(%{"harness" => %{"default" => "stub", "implement" => "claude"}})
      assert snap.harness == %{default: "stub", routes: %{"implement" => "claude"}}

      env = RunDefaults.app_env(snap)
      assert env[:harness_default] == "stub"
      assert env[:harness_routes] == %{"implement" => "claude"}
      assert RunDefaults.set?(snap, "run.harness.default")
      assert RunDefaults.set?(snap, "run.harness.implement")
      refute RunDefaults.set?(snap, "run.harness.plan")
    end

    test "keys/0 lists run.harness.default and every routable key, never init" do
      keys = RunDefaults.keys()
      assert "run.harness.default" in keys
      assert "run.harness.remediation" in keys
      assert "run.harness.auto_remediation" in keys
      refute "run.harness.init" in keys
    end

    test "refuses init, unknown keys, unknown harnesses and non-strings, collecting all" do
      run = %{
        "harness" => %{"init" => "claude", "bogus" => "claude", "plan" => "nope", "tasks" => 3}
      }

      assert {:error, violations} =
               RunDefaults.decode(Jason.encode!(%{"version" => 1, "run" => run}))

      paths = Enum.map(violations, &elem(&1, 0))

      assert paths == [
               "run.harness.bogus",
               "run.harness.init",
               "run.harness.plan",
               "run.harness.tasks"
             ]

      assert {_, _, "is not routable" <> _} = List.keyfind(violations, "run.harness.init", 0)

      assert {_, _, "is not one of claude, stub"} =
               List.keyfind(violations, "run.harness.plan", 0)

      assert {_, _, "must be a string"} = List.keyfind(violations, "run.harness.tasks", 0)
    end

    test "[run.harness] that is not a table is malformed" do
      assert {:error, [{"run.harness", "claude", :malformed}]} =
               RunDefaults.decode(
                 Jason.encode!(%{"version" => 1, "run" => %{"harness" => "claude"}})
               )
    end
  end

  describe "HarnessRoute.parse_option/1 — the run option" do
    alias Autonomous.HarnessRoute

    test "accepts a keyword list or a map, atom or string keys" do
      assert {:ok, %{default: "stub", routes: %{"implement" => "claude"}}} =
               HarnessRoute.parse_option(default: "stub", implement: "claude")

      assert {:ok, %{default: nil, routes: %{"plan" => "stub"}}} =
               HarnessRoute.parse_option(%{"plan" => "stub"})
    end

    test "refuses what the file refuses, with the same reasons" do
      assert {:error, violations} =
               HarnessRoute.parse_option(init: "claude", plan: "nope", tasks: 3, bogus: "claude")

      assert Enum.map(violations, &elem(&1, 0)) ==
               ["run.harness.bogus", "run.harness.init", "run.harness.plan", "run.harness.tasks"]

      assert {:error, [{"run.harness", "x", "must be a table"}]} = HarnessRoute.parse_option("x")
    end
  end
end
