defmodule Autonomous.Web.RunSettingsViewTest do
  use ExUnit.Case, async: true

  alias Autonomous.RunContext
  alias Autonomous.Web.RunSettingsView

  @full RunContext.to_map(%RunContext{
          plan_stack: ["a", "b"],
          pr_base: "main",
          pr_remote: "origin",
          auto_remediation: true,
          auto_remediation_threshold: "high",
          auto_remediation_attempt_limit: 2,
          auto_remediation_model: "opus",
          auto_remediation_exhaustion_policy: "escalate",
          interactive_clarify: false,
          clarify_answer_timeout_s: 600,
          clarify_max_rounds: 3
        })

  # A pre-039 record still carries the two retired keys (FR-017).
  @legacy Map.merge(@full, %{"budget_usd" => 50.0, "containment_profile" => "permissive"})

  test "emits only allowlisted keys and drops bookkeeping and the retired keys" do
    settings =
      Map.merge(@legacy, %{"__given__" => %{x: 1}, :__given__ => %{}, "__x" => 1, "other" => 2})

    keys = settings |> RunSettingsView.rows() |> Enum.map(&elem(&1, 0))

    refute "__given__" in keys
    refute "other" in keys
    refute "containment_profile" in keys
    refute "budget_usd" in keys
  end

  test "atom and string key forms collapse to one row, string wins" do
    rows = RunSettingsView.rows(%{"pr_base" => "main", pr_base: "develop"})
    assert rows == [{"pr_base", "main"}]
  end

  test "atom-keyed settings render" do
    assert RunSettingsView.rows(%{pr_base: "main"}) == [{"pr_base", "main"}]
  end

  test "order is stable (RunContext key order) and keys are unique" do
    keys = @legacy |> RunSettingsView.rows() |> Enum.map(&elem(&1, 0))

    # a record that routed no harness shows no harness row (066), and one with no bugfix
    # feature shows no attempt limit (070)
    assert keys ==
             RunContext.keys()
             |> Enum.map(&Atom.to_string/1)
             |> Enum.reject(
               &(&1 in [
                   "budget_usd",
                   "containment_profile",
                   "harness_default",
                   "harness_routes",
                   "bugfix_max_attempts",
                   "bugfix_max_refixes",
                   "bugfix_accept_deferred"
                 ])
             )

    assert keys == Enum.uniq(keys)
  end

  test "once a route exists its harness rows appear, after the eleven, in key order" do
    rows =
      RunSettingsView.rows(
        Map.merge(@legacy, %{
          "harness_default" => "stub",
          "harness_routes" => %{"plan" => "claude"}
        })
      )

    assert Enum.take(rows, -2) == [
             {"harness_default", "stub"},
             {"harness_routes", "plan=claude"}
           ]
  end

  test "no value contains quoting artefacts" do
    for {_k, v} <- RunSettingsView.rows(@full), do: refute(v =~ ~r/"|%\{/)
  end

  test "a legacy record's budget_usd is never shown (039)" do
    refute Enum.any?(RunSettingsView.rows(@legacy), fn {k, _} -> k == "budget_usd" end)
  end

  test "non-map settings yield no rows" do
    assert RunSettingsView.rows(nil) == []
  end

  describe "format_value/1" do
    test "scalars" do
      assert RunSettingsView.format_value("main") == "main"
      assert RunSettingsView.format_value(:high) == ":high"
      assert RunSettingsView.format_value(nil) == "—"
      assert RunSettingsView.format_value([]) == "—"
      assert RunSettingsView.format_value("") == "—"
      assert RunSettingsView.format_value(3) == "3"
      assert RunSettingsView.format_value(1.5) == "1.5"
      assert RunSettingsView.format_value(true) == "true"
      assert RunSettingsView.format_value(false) == "false"
    end

    test "list is comma-joined" do
      assert RunSettingsView.format_value(["a", :b, 1]) == "a, :b, 1"
      assert RunSettingsView.format_value([]) == "—"
    end

    test "map is sorted k=v without __ keys" do
      assert RunSettingsView.format_value(%{"__z" => 3, b: 2, a: "x", __given__: 1}) == "a=x b=2"
    end

    test "tuple and unrenderable terms never raise" do
      assert RunSettingsView.format_value({:ok, "x"}) == "{:ok, x}"
      assert RunSettingsView.format_value(self()) == "—"
    end
  end

  describe "rows/2 (059 sources)" do
    test "adds the stored source per recorded key; pr_base/pr_remote carry none" do
      sources = %{
        "plan_stack" => "file",
        "auto_remediation" => "run_option",
        "clarify_max_rounds" => "default",
        "interactive_clarify" => "recorded"
      }

      by_key = @full |> RunSettingsView.rows(sources) |> Map.new(fn {k, _v, s} -> {k, s} end)

      assert by_key["plan_stack"] == :file
      assert by_key["auto_remediation"] == :run_option
      assert by_key["clarify_max_rounds"] == :default
      assert by_key["interactive_clarify"] == :recorded
      assert by_key["pr_base"] == nil
      assert by_key["pr_remote"] == nil
    end

    test "nil sources (pre-v11 record) and missing keys read as recorded" do
      by_key = @full |> RunSettingsView.rows(nil) |> Map.new(fn {k, _v, s} -> {k, s} end)
      assert by_key["plan_stack"] == :recorded
      assert by_key["clarify_max_rounds"] == :recorded
      assert by_key["pr_base"] == nil

      partial =
        @full
        |> RunSettingsView.rows(%{"plan_stack" => "file"})
        |> Map.new(fn {k, _v, s} -> {k, s} end)

      assert partial["plan_stack"] == :file
      assert partial["auto_remediation_model"] == :recorded
    end

    test "rows/2 keeps rows/1's keys, values and order" do
      assert Enum.map(RunSettingsView.rows(@full, nil), fn {k, v, _} -> {k, v} end) ==
               RunSettingsView.rows(@full)
    end
  end

  test "a record holding the bug fix settings shows both, after the attempt limit (072)" do
    rows =
      RunSettingsView.rows(
        Map.merge(@legacy, %{
          "bugfix_max_attempts" => 2,
          "bugfix_max_refixes" => 0,
          "bugfix_accept_deferred" => false
        })
      )

    assert Enum.take(rows, -3) == [
             {"bugfix_max_attempts", "2"},
             {"bugfix_max_refixes", "0"},
             {"bugfix_accept_deferred", "false"}
           ]
  end
end
