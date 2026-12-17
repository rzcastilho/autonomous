defmodule Autonomous.RunDefaultsTest do
  @moduledoc "Autonomous.RunDefaults (feature 059): strict decode, key table, app-env mapping, boot."
  # Boot tests write the application environment.
  use ExUnit.Case, async: false

  alias Autonomous.{Config, RunDefaults}

  @env_keys ~w(run_defaults_raw run_defaults plan_stack models auto_remediation
               auto_remediation_threshold auto_remediation_attempt_limit auto_remediation_model
               auto_remediation_exhaustion_policy interactive_clarify clarify_answer_timeout_s
               clarify_max_rounds phase_timeout implement_chunk_timeout_per_task
               implement_max_turns)a

  setup do
    saved = Map.new(@env_keys, &{&1, Application.fetch_env(:autonomous, &1)})

    on_exit(fn ->
      for {key, value} <- saved do
        case value do
          {:ok, v} -> Application.put_env(:autonomous, key, v)
          :error -> Application.delete_env(:autonomous, key)
        end
      end
    end)

    Enum.each(@env_keys, &Application.delete_env(:autonomous, &1))
    :ok
  end

  defp doc(run), do: Jason.encode!(%{"version" => 1, "run" => run})

  @full %{
    "plan_stack" => ["Python 3"],
    "models" => %{"implement" => "opus", "describe" => "sonnet"},
    "analyze" => %{
      "auto_remediation" => false,
      "auto_remediation_threshold" => "Blocker",
      "auto_remediation_attempt_limit" => 3,
      "auto_remediation_model" => "opus",
      "auto_remediation_exhaustion_policy" => "PROCEED"
    },
    "clarify" => %{"interactive" => true, "answer_timeout_s" => 120, "max_rounds" => 2},
    "limits" => %{
      "phase_timeout_min" => 30,
      "implement_chunk_timeout_per_task_min" => 6
    }
  }

  describe "decode/1" do
    test "nil and empty string mean no snapshot" do
      assert RunDefaults.decode(nil) == {:ok, nil}
      assert RunDefaults.decode("") == {:ok, nil}
    end

    test "a full valid table decodes, parsing severity and policy" do
      assert {:ok, t} = RunDefaults.decode(doc(@full))
      assert t.plan_stack == ["Python 3"]
      assert t.models == %{implement: "opus", describe: "sonnet"}
      assert t.analyze.auto_remediation_threshold == :critical
      assert t.analyze.auto_remediation_exhaustion_policy == :proceed
      assert t.analyze.auto_remediation_attempt_limit == 3
      assert t.analyze.auto_remediation == false
      assert t.clarify == %{interactive: true, answer_timeout_s: 120, max_rounds: 2}
      assert t.limits.phase_timeout_min == 30
    end

    test "an empty plan_stack is valid" do
      assert {:ok, %{plan_stack: []}} = RunDefaults.decode(doc(%{"plan_stack" => []}))
    end

    @bad [
      {"run.plan_stack", %{"plan_stack" => "x"}},
      {"run.plan_stack", %{"plan_stack" => ["  "]}},
      {"run.models.implement", %{"models" => %{"implement" => "haiku"}}},
      {"run.models.deploy", %{"models" => %{"deploy" => "opus"}}},
      {"run.analyze.auto_remediation", %{"analyze" => %{"auto_remediation" => "yes"}}},
      {"run.analyze.auto_remediation_threshold",
       %{"analyze" => %{"auto_remediation_threshold" => "severe"}}},
      {"run.analyze.auto_remediation_attempt_limit",
       %{"analyze" => %{"auto_remediation_attempt_limit" => 0}}},
      {"run.analyze.auto_remediation_attempt_limit",
       %{"analyze" => %{"auto_remediation_attempt_limit" => true}}},
      {"run.analyze.auto_remediation_model", %{"analyze" => %{"auto_remediation_model" => "x"}}},
      {"run.analyze.auto_remediation_exhaustion_policy",
       %{"analyze" => %{"auto_remediation_exhaustion_policy" => "retry"}}},
      {"run.clarify.interactive", %{"clarify" => %{"interactive" => 1}}},
      {"run.clarify.answer_timeout_s", %{"clarify" => %{"answer_timeout_s" => 59}}},
      {"run.clarify.max_rounds", %{"clarify" => %{"max_rounds" => 6}}},
      {"run.limits.phase_timeout_min", %{"limits" => %{"phase_timeout_min" => 0}}},
      {"run.limits.implement_max_turns", %{"limits" => %{"implement_max_turns" => 1.5}}},
      {"run.limits.implement_chunk_timeout_per_task_min",
       %{"limits" => %{"implement_chunk_timeout_per_task_min" => "4"}}},
      {"run.pr_base", %{"pr_base" => "main"}},
      {"run.limits.bogus", %{"limits" => %{"bogus" => 1}}}
    ]

    for {key, run} <- @bad do
      test "rejects #{key} with #{inspect(run)}" do
        assert {:error, violations} = RunDefaults.decode(doc(unquote(Macro.escape(run))))
        assert Enum.any?(violations, fn {k, _v, _r} -> k == unquote(key) end)
      end
    end

    test "collects every violation, not just the first" do
      run = %{
        "models" => %{"deploy" => "opus"},
        "limits" => %{"phase_timeout_min" => 0},
        "clarify" => %{"max_rounds" => 9}
      }

      assert {:error, violations} = RunDefaults.decode(doc(run))

      assert Enum.map(violations, &elem(&1, 0)) ==
               ["run.clarify.max_rounds", "run.limits.phase_timeout_min", "run.models.deploy"]
    end

    test "malformed JSON, wrong version and a non-object run are malformed" do
      for raw <- ["{", ~s({"version":2,"run":{}}), ~s({"version":1,"run":[]}), "[]"] do
        assert {:error, [{"run", ^raw, :malformed}]} = RunDefaults.decode(raw)
      end
    end
  end

  describe "keys/0 and set?/2" do
    test "keys/0 lists every FR-001 key once" do
      keys = RunDefaults.keys()
      assert keys == Enum.uniq(keys)
      assert "run.plan_stack" in keys
      assert "run.models.implement" in keys
      assert "run.analyze.auto_remediation_exhaustion_policy" in keys
      assert "run.clarify.max_rounds" in keys
      refute "run.limits.implement_max_turns" in keys
      refute "run.pr_base" in keys
    end

    test "set?/2 reflects what the file declares" do
      {:ok, t} = RunDefaults.decode(doc(@full))
      assert RunDefaults.set?(t, "run.plan_stack")
      assert RunDefaults.set?(t, "run.models.implement")
      refute RunDefaults.set?(t, "run.models.plan")
      assert RunDefaults.set?(t, "run.analyze.auto_remediation_model")
      refute RunDefaults.set?(nil, "run.plan_stack")

      {:ok, only} = RunDefaults.decode(doc(%{"limits" => %{"phase_timeout_min" => 9}}))
      refute RunDefaults.set?(only, "run.limits.implement_chunk_timeout_per_task_min")
      refute RunDefaults.set?(only, "run.plan_stack")
    end
  end

  describe "run.bugfix (070)" do
    test "max_attempts becomes the app env the Config accessor reads" do
      {:ok, t} =
        RunDefaults.decode(
          Jason.encode!(%{"version" => 1, "run" => %{"bugfix" => %{"max_attempts" => 3}}})
        )

      assert RunDefaults.app_env(t) == [bugfix_max_attempts: 3]
      assert RunDefaults.set?(t, "run.bugfix.max_attempts")
    end

    test "out of range and unknown keys are refused by name" do
      doc = %{"version" => 1, "run" => %{"bugfix" => %{"max_attempts" => 6, "nope" => 1}}}

      assert {:error, violations} = RunDefaults.decode(Jason.encode!(doc))

      assert violations == [
               {"run.bugfix.max_attempts", 6, "is not an integer from 1 to 5"},
               {"run.bugfix.nope", 1, :unknown_key}
             ]
    end

    test "a model declared for a bugfix phase is checked against its routed harness" do
      doc = %{
        "version" => 1,
        "run" => %{"models" => %{"review" => "gpt-5"}}
      }

      assert {:error, [{"run.models.review", "gpt-5", _}]} =
               RunDefaults.decode(Jason.encode!(doc))
    end
  end

  describe "app_env/2" do
    test "maps every key to the accessor's app-env key (minutes become ms)" do
      {:ok, t} = RunDefaults.decode(doc(@full))
      env = RunDefaults.app_env(t, %{implement: "sonnet", plan: "opus", describe: "opus"})

      assert env[:plan_stack] == ["Python 3"]
      assert env[:models] == %{implement: "opus", plan: "opus", describe: "sonnet"}
      assert env[:auto_remediation] == false
      assert env[:auto_remediation_threshold] == :critical
      assert env[:auto_remediation_exhaustion_policy] == :proceed
      assert env[:interactive_clarify] == true
      assert env[:clarify_answer_timeout_s] == 120
      assert env[:phase_timeout] == :timer.minutes(30)
      assert env[:implement_chunk_timeout_per_task] == :timer.minutes(6)
    end

    test "never adds :init to the models map (feature 061, FR-020)" do
      {:ok, t} = RunDefaults.decode(doc(@full))
      refute Map.has_key?(RunDefaults.app_env(t)[:models], :init)
    end

    test "writes only what the file sets" do
      {:ok, t} = RunDefaults.decode(doc(%{"limits" => %{"phase_timeout_min" => 9}}))
      assert RunDefaults.app_env(t) == [phase_timeout: :timer.minutes(9)]
      assert RunDefaults.app_env(nil) == []
    end
  end

  describe "boot!/0" do
    test "no snapshot writes nothing" do
      before = Application.get_all_env(:autonomous)
      assert RunDefaults.boot!() == :ok
      assert Application.get_all_env(:autonomous) == before
      assert RunDefaults.current() == nil
    end

    test "a valid snapshot reaches every Config accessor" do
      Application.put_env(:autonomous, :run_defaults_raw, doc(@full))
      assert RunDefaults.boot!() == :ok

      assert Config.plan_stack() == ["Python 3"]
      assert Config.model_for(:implement) == "opus"
      assert Config.model_for(:describe) == "sonnet"
      assert Config.model_for(:plan) == "opus"
      refute Config.auto_remediation?()
      assert Config.auto_remediation_threshold() == :critical
      assert Config.auto_remediation_attempt_limit() == 3
      assert Config.auto_remediation_model() == "opus"
      assert Config.auto_remediation_exhaustion_policy() == :proceed
      assert Config.interactive_clarify?()
      assert Config.clarify_answer_timeout_s() == 120
      assert Config.clarify_max_rounds() == 2
      assert Config.phase_timeout() == :timer.minutes(30)
      assert Config.implement_chunk_timeout_per_task() == :timer.minutes(6)
      assert %RunDefaults{} = RunDefaults.current()
    end

    test "a key the file leaves out keeps its default" do
      Application.put_env(
        :autonomous,
        :run_defaults_raw,
        doc(%{"models" => %{"implement" => "opus"}})
      )

      RunDefaults.boot!()
      assert Config.model_for(:implement) == "opus"
      assert Config.model_for(:specify) == "sonnet"
      assert Config.auto_remediation_attempt_limit() == 2
    end

    test "an invalid snapshot raises naming every key" do
      raw = doc(%{"limits" => %{"phase_timeout_min" => 0}, "models" => %{"deploy" => "opus"}})
      Application.put_env(:autonomous, :run_defaults_raw, raw)

      error = assert_raise RunDefaults.InvalidError, fn -> RunDefaults.boot!() end
      assert error.message =~ "run.limits.phase_timeout_min"
      assert error.message =~ "run.models.deploy"
      assert error.message =~ "fix .autonomous.toml and restart the container"
      assert length(error.violations) == 2
    end
  end

  describe "resume/continue resolution of models and limits (059, clarification 3)" do
    test "models follow live edit, then file snapshot, then default" do
      default_plan = Config.model_for(:plan)

      Application.put_env(
        :autonomous,
        :run_defaults_raw,
        doc(%{"models" => %{"implement" => "opus"}})
      )

      assert RunDefaults.boot!() == :ok

      # file wins over the default for the declared phase; others keep the default
      assert Config.model_for(:implement) == "opus"
      assert Config.model_for(:plan) == default_plan

      # a live edit after boot wins over the file for that phase only
      Application.put_env(:autonomous, :models, Map.put(Config.models(), :implement, "sonnet"))
      assert Config.model_for(:implement) == "sonnet"
    end

    test "limits follow the file snapshot, then the default, with no option layer" do
      default_chunk = Config.implement_chunk_timeout_per_task()

      Application.put_env(
        :autonomous,
        :run_defaults_raw,
        doc(%{"limits" => %{"phase_timeout_min" => 7}})
      )

      assert RunDefaults.boot!() == :ok
      assert Config.phase_timeout() == :timer.minutes(7)
      assert Config.implement_chunk_timeout_per_task() == default_chunk
    end
  end
end
