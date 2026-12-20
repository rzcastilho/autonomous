defmodule Autonomous.RunContextTest do
  # async: false — mutates global Config app env for the Config-fallback cases.
  use ExUnit.Case, async: false

  alias Autonomous.RunContext

  @config_keys [
    :plan_stack,
    :pr_base,
    :pr_remote,
    :auto_remediation,
    :auto_remediation_threshold,
    :auto_remediation_attempt_limit,
    :auto_remediation_model,
    :auto_remediation_exhaustion_policy,
    :interactive_clarify,
    :clarify_answer_timeout_s,
    :clarify_max_rounds
  ]

  setup do
    prev = for k <- @config_keys, do: {k, Application.get_env(:autonomous, k)}

    on_exit(fn ->
      for {k, v} <- prev do
        if v,
          do: Application.put_env(:autonomous, k, v),
          else: Application.delete_env(:autonomous, k)
      end
    end)

    :ok
  end

  describe "capture/1" do
    test "resolves each field from opts when present" do
      opts = [
        plan_stack: ["a", "b"],
        pr_base: "develop",
        pr_remote: "upstream",
        auto_remediation: false,
        auto_remediation_threshold: :critical,
        auto_remediation_attempt_limit: 3,
        auto_remediation_model: "opus",
        auto_remediation_exhaustion_policy: :proceed,
        interactive_clarify: true,
        clarify_answer_timeout_s: 120,
        clarify_max_rounds: 2
      ]

      assert RunContext.capture(opts) == %RunContext{
               plan_stack: ["a", "b"],
               pr_base: "develop",
               pr_remote: "upstream",
               auto_remediation: false,
               auto_remediation_threshold: "critical",
               auto_remediation_attempt_limit: 3,
               auto_remediation_model: "opus",
               auto_remediation_exhaustion_policy: "proceed",
               interactive_clarify: true,
               clarify_answer_timeout_s: 120,
               clarify_max_rounds: 2
             }
    end

    test "falls back to live Config when opts is absent/empty" do
      Application.put_env(:autonomous, :plan_stack, ["x"])
      Application.put_env(:autonomous, :pr_base, "trunk")
      Application.put_env(:autonomous, :pr_remote, "origin2")
      Application.put_env(:autonomous, :auto_remediation, false)
      Application.put_env(:autonomous, :auto_remediation_threshold, :medium)
      Application.put_env(:autonomous, :auto_remediation_attempt_limit, 4)
      Application.put_env(:autonomous, :auto_remediation_model, "sonnet")
      Application.put_env(:autonomous, :auto_remediation_exhaustion_policy, :proceed)
      Application.put_env(:autonomous, :interactive_clarify, true)
      Application.put_env(:autonomous, :clarify_answer_timeout_s, 600)
      Application.put_env(:autonomous, :clarify_max_rounds, 1)

      assert RunContext.capture([]) == %RunContext{
               plan_stack: ["x"],
               pr_base: "trunk",
               pr_remote: "origin2",
               auto_remediation: false,
               auto_remediation_threshold: "medium",
               auto_remediation_attempt_limit: 4,
               auto_remediation_model: "sonnet",
               auto_remediation_exhaustion_policy: "proceed",
               interactive_clarify: true,
               clarify_answer_timeout_s: 600,
               clarify_max_rounds: 1
             }
    end

    test "resolves each field independently — opts-present for one, Config-fallback for the rest" do
      Application.put_env(:autonomous, :pr_base, "trunk")

      ctx = RunContext.capture(pr_remote: "upstream")
      assert ctx.pr_remote == "upstream"
      assert ctx.pr_base == "trunk"
    end

    test "defaults (no opts, no Config override) resolve auto_remediation on with threshold \"high\"" do
      ctx = RunContext.capture([])
      assert ctx.auto_remediation == true
      assert ctx.auto_remediation_threshold == "high"
      assert ctx.auto_remediation_attempt_limit == 2
      assert ctx.auto_remediation_model == nil
      assert ctx.auto_remediation_exhaustion_policy == "escalate"
    end

    test "auto_remediation_threshold is always stored as a string, never an atom" do
      assert RunContext.capture(auto_remediation_threshold: :low).auto_remediation_threshold ==
               "low"

      assert RunContext.capture(auto_remediation_threshold: "low").auto_remediation_threshold ==
               "low"
    end

    test "auto_remediation_exhaustion_policy is always stored as a string, never an atom (feature 021)" do
      assert RunContext.capture(auto_remediation_exhaustion_policy: :proceed).auto_remediation_exhaustion_policy ==
               "proceed"

      assert RunContext.capture(auto_remediation_exhaustion_policy: "proceed").auto_remediation_exhaustion_policy ==
               "proceed"
    end

    test "an opts-supplied :proceed does not change the default a later opts-less capture sees (FR-012)" do
      RunContext.capture(auto_remediation_exhaustion_policy: :proceed)
      assert RunContext.capture([]).auto_remediation_exhaustion_policy == "escalate"
    end

    test "defaults (no opts, no Config override) resolve interactive_clarify off (029, FR-002)" do
      ctx = RunContext.capture([])
      assert ctx.interactive_clarify == false
      assert ctx.clarify_answer_timeout_s == 1_800
      assert ctx.clarify_max_rounds == 3
    end

    test "039: the retired containment_profile is not captured" do
      refute Map.has_key?(RunContext.capture([]), :containment_profile)
    end

    test "resolves the interactive-clarify fields from opts when present" do
      ctx =
        RunContext.capture(
          interactive_clarify: true,
          clarify_answer_timeout_s: 90,
          clarify_max_rounds: 5
        )

      assert ctx.interactive_clarify == true
      assert ctx.clarify_answer_timeout_s == 90
      assert ctx.clarify_max_rounds == 5
    end
  end

  describe "to_map/1" do
    test "produces a JSON-ready string-keyed map of exactly the recorded settings" do
      ctx = %RunContext{
        plan_stack: ["research", "plan"],
        pr_base: "main",
        pr_remote: "origin",
        auto_remediation: true,
        auto_remediation_threshold: "high",
        auto_remediation_attempt_limit: 2,
        auto_remediation_model: nil,
        auto_remediation_exhaustion_policy: "escalate",
        interactive_clarify: false,
        clarify_answer_timeout_s: 1_800,
        clarify_max_rounds: 3
      }

      assert RunContext.to_map(ctx) == %{
               "plan_stack" => ["research", "plan"],
               "pr_base" => "main",
               "pr_remote" => "origin",
               "auto_remediation" => true,
               "auto_remediation_threshold" => "high",
               "auto_remediation_attempt_limit" => 2,
               "auto_remediation_model" => nil,
               "auto_remediation_exhaustion_policy" => "escalate",
               "interactive_clarify" => false,
               "clarify_answer_timeout_s" => 1_800,
               "clarify_max_rounds" => 3
             }
    end

    test "map keys are exactly the recorded settings, nothing else (039: no budget_usd)" do
      map = RunContext.to_map(%RunContext{})

      assert Map.keys(map) |> Enum.sort() ==
               Enum.sort([
                 "plan_stack",
                 "pr_base",
                 "pr_remote",
                 "auto_remediation",
                 "auto_remediation_threshold",
                 "auto_remediation_attempt_limit",
                 "auto_remediation_model",
                 "auto_remediation_exhaustion_policy",
                 "interactive_clarify",
                 "clarify_answer_timeout_s",
                 "clarify_max_rounds"
               ])
    end
  end

  describe "from_map/1" do
    test "nil returns an all-nil struct" do
      assert RunContext.from_map(nil) == %RunContext{}
    end

    test "empty map returns an all-nil struct" do
      assert RunContext.from_map(%{}) == %RunContext{}
    end

    test "039: a pre-039 record's containment_profile key is ignored on read" do
      assert RunContext.from_map(%{"pr_base" => "trunk", "containment_profile" => "permissive"}) ==
               %RunContext{pr_base: "trunk"}
    end

    test "partial map populates only present keys, leaving the rest nil" do
      assert RunContext.from_map(%{"pr_base" => "trunk"}) ==
               %RunContext{pr_base: "trunk"}
    end

    test "039: a pre-039 record's budget_usd key is ignored on read" do
      assert RunContext.from_map(%{"pr_base" => "trunk", "budget_usd" => 10.0}) ==
               %RunContext{pr_base: "trunk"}
    end

    test "never raises on an unexpected/extra key" do
      assert RunContext.from_map(%{"pr_base" => "trunk", "unexpected" => "ignored"}) ==
               %RunContext{pr_base: "trunk"}
    end

    test "round-trips the five auto-remediation fields through to_map/from_map" do
      ctx = %RunContext{
        auto_remediation: false,
        auto_remediation_threshold: "critical",
        auto_remediation_attempt_limit: 5,
        auto_remediation_model: "opus",
        auto_remediation_exhaustion_policy: "proceed"
      }

      assert ctx |> RunContext.to_map() |> RunContext.from_map() == ctx
    end

    test "round-trips the three interactive-clarify fields through to_map/from_map (029)" do
      ctx = %RunContext{
        interactive_clarify: true,
        clarify_answer_timeout_s: 300,
        clarify_max_rounds: 4
      }

      assert ctx |> RunContext.to_map() |> RunContext.from_map() == ctx
    end
  end

  describe "merge_detailed/2 (059)" do
    test "reports the keys taken from the record, separate from fell_back" do
      recorded = %RunContext{auto_remediation_threshold: "high", clarify_max_rounds: 3}

      {merged, fell_back, taken} =
        RunContext.merge_detailed([clarify_max_rounds: 1], recorded)

      assert taken == [:auto_remediation_threshold]
      refute :clarify_max_rounds in taken
      refute :clarify_max_rounds in fell_back
      refute :auto_remediation_threshold in fell_back
      assert Keyword.get(merged, :auto_remediation_threshold) == "high"
      assert Keyword.get(merged, :clarify_max_rounds) == 1
      # eleven recorded keys + the two harness keys (066), minus the two the record supplied
      assert length(fell_back) == 14
      assert :harness_routes in fell_back
    end

    test "merge/2 stays the first two elements of merge_detailed/2" do
      recorded = %RunContext{pr_base: "trunk", plan_stack: ["a"]}
      opts = [pr_remote: "up"]
      {m, f, _t} = RunContext.merge_detailed(opts, recorded)
      assert RunContext.merge(opts, recorded) == {m, f}
    end
  end

  # option > recorded > file > default. The file tier is the app env a boot
  # snapshot wrote (`RunDefaults.boot!/0`); `capture/1` reads it through Config.
  describe "precedence with a file-declared default (059)" do
    @file_value 4

    setup do
      Application.put_env(:autonomous, :auto_remediation_attempt_limit, @file_value)
      :ok
    end

    test "option beats recorded and file" do
      recorded = %RunContext{auto_remediation_attempt_limit: 2}
      {merged, _f, _t} = RunContext.merge_detailed([auto_remediation_attempt_limit: 5], recorded)
      assert RunContext.capture(merged).auto_remediation_attempt_limit == 5
    end

    test "recorded beats file" do
      recorded = %RunContext{auto_remediation_attempt_limit: 2}
      {merged, _f, taken} = RunContext.merge_detailed([], recorded)
      assert :auto_remediation_attempt_limit in taken
      assert RunContext.capture(merged).auto_remediation_attempt_limit == 2
    end

    test "a recorded nil falls through to the file value" do
      {merged, fell_back, _t} = RunContext.merge_detailed([], %RunContext{})
      assert :auto_remediation_attempt_limit in fell_back
      assert RunContext.capture(merged).auto_remediation_attempt_limit == @file_value
    end

    test "with no file value a recorded nil falls through to the default" do
      Application.delete_env(:autonomous, :auto_remediation_attempt_limit)
      {merged, _f, _t} = RunContext.merge_detailed([], %RunContext{})

      assert RunContext.capture(merged).auto_remediation_attempt_limit ==
               Autonomous.Config.auto_remediation_attempt_limit()
    end

    test "a new run ignores an old run's record: capture/1 with no merge reads the file" do
      assert RunContext.capture([]).auto_remediation_attempt_limit == @file_value
    end
  end

  describe "merge/2" do
    test "an opts-supplied key always wins over recorded" do
      recorded = %RunContext{pr_base: "trunk"}
      {merged, fell_back} = RunContext.merge([pr_base: "develop"], recorded)

      assert Keyword.get(merged, :pr_base) == "develop"
      refute :pr_base in fell_back
    end

    test "a recorded non-nil value is injected into merged_opts when opts lacks the key" do
      recorded = %RunContext{plan_stack: "Python 3"}
      {merged, fell_back} = RunContext.merge([], recorded)

      assert Keyword.get(merged, :plan_stack) == "Python 3"
      refute :plan_stack in fell_back
    end

    test "039: recorded budget_usd/containment_profile are never carried into merged opts" do
      {merged, fell_back} = RunContext.merge([], %RunContext{})

      refute Keyword.has_key?(merged, :budget_usd)
      refute Keyword.has_key?(merged, :containment_profile)
      refute :budget_usd in fell_back
      refute :containment_profile in fell_back
    end

    test "a key present in neither is left absent and reported in fell_back_keys" do
      {merged, fell_back} = RunContext.merge([], %RunContext{})

      assert Keyword.fetch(merged, :pr_base) == :error
      assert :pr_base in fell_back
      assert length(fell_back) == 16
    end

    test "explicit opt > recorded > absent precedence holds for the auto-remediation fields too" do
      recorded = %RunContext{
        auto_remediation: false,
        auto_remediation_threshold: "critical",
        auto_remediation_attempt_limit: 4,
        auto_remediation_exhaustion_policy: "proceed"
      }

      {merged, fell_back} = RunContext.merge([auto_remediation: true], recorded)

      assert Keyword.get(merged, :auto_remediation) == true
      assert Keyword.get(merged, :auto_remediation_threshold) == "critical"
      assert Keyword.get(merged, :auto_remediation_attempt_limit) == 4
      assert Keyword.get(merged, :auto_remediation_exhaustion_policy) == "proceed"
      assert Keyword.fetch(merged, :auto_remediation_model) == :error
      assert :auto_remediation_model in fell_back
    end

    test "explicit opt > recorded > absent precedence holds for the interactive-clarify fields too (029)" do
      recorded = %RunContext{interactive_clarify: true, clarify_answer_timeout_s: 300}

      {merged, fell_back} = RunContext.merge([interactive_clarify: false], recorded)

      assert Keyword.get(merged, :interactive_clarify) == false
      assert Keyword.get(merged, :clarify_answer_timeout_s) == 300
      assert Keyword.fetch(merged, :clarify_max_rounds) == :error
      assert :clarify_max_rounds in fell_back
    end

    test "a pre-029 recorded run without the interactive-clarify keys falls back to Config defaults" do
      recorded = %RunContext{pr_base: "trunk"}

      {merged, fell_back} = RunContext.merge([], recorded)

      assert Keyword.fetch(merged, :interactive_clarify) == :error
      assert :interactive_clarify in fell_back
      assert :clarify_answer_timeout_s in fell_back
      assert :clarify_max_rounds in fell_back
    end

    test "result is independent of opts vs recorded argument precedence order" do
      opts = [plan_stack: "Elixir"]
      recorded = %RunContext{plan_stack: "Python 3", pr_base: "develop"}

      {merged, _fell_back} = RunContext.merge(opts, recorded)

      assert Keyword.get(merged, :plan_stack) == "Elixir"
      assert Keyword.get(merged, :pr_base) == "develop"
    end

    test "never injects a nil value for a field the recorded struct doesn't have" do
      {merged, _fell_back} = RunContext.merge([], %RunContext{pr_base: nil})
      refute Keyword.has_key?(merged, :pr_base)
    end
  end
end

defmodule Autonomous.RunContextBugfixTest do
  # Feature 070 (T047): the bugfix attempt limit as a run setting. async: false — app env.
  use ExUnit.Case, async: false

  alias Autonomous.{Config, RunContext}

  setup do
    prior = Application.fetch_env(:autonomous, :bugfix_max_attempts)
    Application.delete_env(:autonomous, :bugfix_max_attempts)

    on_exit(fn ->
      case prior do
        {:ok, v} -> Application.put_env(:autonomous, :bugfix_max_attempts, v)
        :error -> Application.delete_env(:autonomous, :bugfix_max_attempts)
      end
    end)
  end

  test "not declared: nothing is recorded, so a spec-driven record is unchanged" do
    ctx = RunContext.capture([])
    assert ctx.bugfix_max_attempts == nil
    refute Map.has_key?(RunContext.to_map(ctx), "bugfix_max_attempts")
  end

  test "run option > recorded > file" do
    Application.put_env(:autonomous, :bugfix_max_attempts, 3)
    assert Config.bugfix_max_attempts() == 3
    assert RunContext.capture([]).bugfix_max_attempts == 3

    recorded = RunContext.from_map(%{"bugfix_max_attempts" => 4})

    {merged, _} = RunContext.merge([], recorded)
    assert RunContext.capture(merged).bugfix_max_attempts == 4

    {merged, _} = RunContext.merge([bugfix_max_attempts: 5], recorded)
    assert RunContext.capture(merged).bugfix_max_attempts == 5
  end

  test "round-trips through the recorded map" do
    ctx = RunContext.capture(bugfix_max_attempts: 1)
    assert RunContext.to_map(ctx)["bugfix_max_attempts"] == 1
    assert RunContext.from_map(RunContext.to_map(ctx)).bugfix_max_attempts == 1
  end

  # Feature 072: the re-fix bound and the verify-after-merge opt-in follow the same rules.
  describe "bugfix_max_refixes and bugfix_accept_deferred (072)" do
    setup do
      keys = [:bugfix_max_refixes, :bugfix_accept_deferred]
      prior = for k <- keys, do: {k, Application.fetch_env(:autonomous, k)}
      Enum.each(keys, &Application.delete_env(:autonomous, &1))

      on_exit(fn ->
        for {k, p} <- prior do
          case p do
            {:ok, v} -> Application.put_env(:autonomous, k, v)
            :error -> Application.delete_env(:autonomous, k)
          end
        end
      end)
    end

    test "not declared: nothing is recorded" do
      map = RunContext.to_map(RunContext.capture([]))
      refute Map.has_key?(map, "bugfix_max_refixes")
      refute Map.has_key?(map, "bugfix_accept_deferred")
    end

    test "run option > recorded > file, and false is a real value" do
      Application.put_env(:autonomous, :bugfix_max_refixes, 2)
      Application.put_env(:autonomous, :bugfix_accept_deferred, true)
      assert RunContext.capture([]).bugfix_max_refixes == 2
      assert RunContext.capture([]).bugfix_accept_deferred == true

      recorded =
        RunContext.from_map(%{"bugfix_max_refixes" => 0, "bugfix_accept_deferred" => false})

      {merged, _, taken} = RunContext.merge_detailed([], recorded)
      assert :bugfix_max_refixes in taken and :bugfix_accept_deferred in taken
      assert RunContext.capture(merged).bugfix_max_refixes == 0
      assert RunContext.capture(merged).bugfix_accept_deferred == false

      {merged, _} = RunContext.merge([bugfix_max_refixes: 3], recorded)
      assert RunContext.capture(merged).bugfix_max_refixes == 3
    end

    test "round-trips through the recorded map, false included" do
      ctx = RunContext.capture(bugfix_max_refixes: 0, bugfix_accept_deferred: false)
      map = RunContext.to_map(ctx)
      assert map["bugfix_max_refixes"] == 0
      assert map["bugfix_accept_deferred"] == false
      restored = RunContext.from_map(map)
      assert restored.bugfix_max_refixes == 0
      assert restored.bugfix_accept_deferred == false
    end

    test "the validators and the report wording" do
      assert Autonomous.Bugfix.valid_max_refixes?(0)
      assert Autonomous.Bugfix.valid_max_refixes?(3)
      refute Autonomous.Bugfix.valid_max_refixes?(4)
      refute Autonomous.Bugfix.valid_max_refixes?(-1)
      refute Autonomous.Bugfix.valid_max_refixes?("1")
      assert Autonomous.Bugfix.default_max_refixes() == 1

      assert Autonomous.Report.format_reason(
               {:preflight,
                [{:invalid_bugfix_max_refixes, 4}, {:invalid_bugfix_accept_deferred, "yes"}]}
             ) ==
               "preflight failed: bugfix_max_refixes 4 is not an integer from 0 to 3; " <>
                 ~s|bugfix_accept_deferred "yes" is not a boolean|
    end
  end
end
