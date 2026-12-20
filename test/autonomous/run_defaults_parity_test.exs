defmodule Autonomous.RunDefaultsParityTest.IntCases do
  @moduledoc false
  def build({lo, hi}) do
    ok = for n <- Enum.uniq([lo, hi || lo + 1000]), do: {Integer.to_string(n), n}

    bad =
      [
        {Integer.to_string(lo - 1), lo - 1},
        {"true", true},
        {~s("#{lo}"), "#{lo}"},
        {"#{lo}.5", lo + 0.5}
      ] ++
        if hi, do: [{Integer.to_string(hi + 1), hi + 1}], else: []

    {ok, bad}
  end
end

defmodule Autonomous.RunDefaultsParityTest do
  @moduledoc """
  Feature 059 (R6, FR-015): the host validator (`scripts/target_file.py check`) and the
  orchestrator decoder (`RunDefaults.decode/1`) accept and reject the same values, for
  every key of `RunDefaults.keys/0`.
  """
  use ExUnit.Case, async: true
  use Autonomous.TargetFileCase

  alias Autonomous.RunDefaultsParityTest.IntCases

  alias Autonomous.RunDefaults

  # {toml literal, json value}
  @str_enum_ok [{~s("opus"), "opus"}, {~s("sonnet"), "sonnet"}]
  @str_enum_bad [
    {~s("haiku"), "haiku"},
    {~s(""), ""},
    {"1", 1},
    {"true", true}
  ]
  @bool_ok [{"true", true}, {"false", false}]
  @bool_bad [{~s("true"), "true"}, {"1", 1}, {"0", 0}]

  @cases %{
    "run.plan_stack" =>
      {[{~s(["Python 3"]), ["Python 3"]}, {"[]", []}],
       [{~s("Python 3"), "Python 3"}, {~s(["  "]), ["  "]}, {"[1]", [1]}]},
    "run.analyze.auto_remediation" => {@bool_ok, @bool_bad},
    "run.analyze.auto_remediation_threshold" =>
      {[
         {~s("high"), "high"},
         {~s("HIGH"), "HIGH"},
         {~s("Low"), "Low"},
         {~s("critical"), "critical"},
         {~s("Blocker"), "Blocker"}
       ], [{~s("severe"), "severe"}, {~s(""), ""}, {"3", 3}, {"true", true}]},
    "run.analyze.auto_remediation_attempt_limit" => IntCases.build({1, 5}),
    "run.analyze.auto_remediation_model" => {@str_enum_ok, @str_enum_bad},
    "run.analyze.auto_remediation_exhaustion_policy" =>
      {[{~s("escalate"), "escalate"}, {~s("proceed"), "proceed"}, {~s("PROCEED"), "PROCEED"}],
       [{~s("retry"), "retry"}, {~s(""), ""}, {"true", true}]},
    "run.clarify.interactive" => {@bool_ok, @bool_bad},
    "run.clarify.answer_timeout_s" => IntCases.build({60, 86_400}),
    "run.clarify.max_rounds" => IntCases.build({1, 5}),
    "run.limits.phase_timeout_min" => IntCases.build({1, nil}),
    "run.limits.implement_chunk_timeout_per_task_min" => IntCases.build({1, nil}),
    "run.bugfix.max_attempts" => IntCases.build({1, 5}),
    "run.bugfix.max_refixes" => IntCases.build({0, 3}),
    "run.bugfix.accept_deferred" =>
      {@bool_ok, @bool_bad ++ [{~s("yes"), "yes"}, {~s("true"), "true"}]}
  }

  @model_cases {@str_enum_ok, @str_enum_bad}

  # 066: `[run.harness]` names a catalog harness (shipped: claude). The full matrix of the
  # contract (non-table, cross-key model rule) is in the phase-4 tests.
  @harness_cases {[{~s("claude"), "claude"}],
                  [{~s("nope"), "nope"}, {~s(""), ""}, {"1", 1}, {"true", true}]}

  defp case_for("run.models." <> _), do: @model_cases
  defp case_for("run.harness." <> _), do: @harness_cases
  defp case_for(key), do: Map.fetch!(@cases, key)

  # extra keys the grammar must refuse on both sides
  @unknown [
    {"run.models.deploy", {~s("opus"), "opus"}},
    {"run.pr_base", {~s("main"), "main"}},
    {"run.pr_remote", {~s("origin"), "origin"}},
    {"run.harness.init", {~s("claude"), "claude"}},
    {"run.harness.bogus", {~s("claude"), "claude"}},
    {"run.limits.bogus", {"1", 1}},
    {"run.analyze.bogus", {"true", true}},
    {"run.bugfix.bogus", {"1", 1}},
    {"run.bogus", {"1", 1}}
  ]

  defp toml(key, literal) do
    ["run" | path] = String.split(key, ".")
    {table, name} = Enum.split(path, -1)
    header = Enum.join(["run" | table], ".")
    "version = 1\n\n[#{header}]\n#{hd(name)} = #{literal}\n"
  end

  defp doc(key, value) do
    ["run" | path] = String.split(key, ".")
    run = put_in(%{}, Enum.map(path, &Access.key(&1, %{})), value)
    Jason.encode!(%{"version" => 1, "run" => run})
  end

  defp verdicts(repo, key, {literal, value}) do
    write_target_file(repo, toml(key, literal))
    {status, _out} = run_target_file(repo)
    host = if status == 0, do: :ok, else: :error

    orchestrator =
      case RunDefaults.decode(doc(key, value)) do
        {:ok, _} -> :ok
        {:error, _} -> :error
      end

    {host, orchestrator}
  end

  test "the case table covers exactly RunDefaults.keys/0" do
    covered =
      @cases
      |> Map.keys()
      |> Kernel.++(for "run.models." <> _ = k <- RunDefaults.keys(), do: k)
      |> Kernel.++(for "run.harness." <> _ = k <- RunDefaults.keys(), do: k)
      |> Enum.sort()

    assert covered == Enum.sort(RunDefaults.keys())
  end

  for key <- Autonomous.RunDefaults.keys() do
    test "host and orchestrator agree on #{key}", %{repo: repo} do
      key = unquote(key)
      {ok, bad} = case_for(key)

      for c <- ok do
        assert verdicts(repo, key, c) == {:ok, :ok}, "#{key} should accept #{inspect(c)}"
      end

      for c <- bad do
        assert verdicts(repo, key, c) == {:error, :error}, "#{key} should reject #{inspect(c)}"
      end
    end
  end

  for {key, case} <- @unknown do
    test "both sides refuse unknown key #{key}", %{repo: repo} do
      assert verdicts(repo, unquote(key), unquote(Macro.escape(case))) == {:error, :error}
    end
  end

  test "an empty [run] table is no snapshot on both sides", %{repo: repo} do
    write_target_file(repo, "version = 1\n\n[run]\n")
    assert {0, _} = run_target_file(repo)
    assert {0, ""} = run_defaults(repo)

    assert RunDefaults.decode(Jason.encode!(%{"version" => 1, "run" => %{}})) ==
             {:ok, %RunDefaults{}}
  end

  test "run.models.init is refused on both sides with matching reasons (061, R12)", %{repo: repo} do
    write_target_file(repo, "version = 1\n\n[run.models]\ninit = \"opus\"\n")
    {status, out} = run_target_file(repo)
    assert status == 2
    assert out =~ "run.models.init"
    assert out =~ "unknown phase"

    assert {:error, violations} =
             RunDefaults.decode(
               Jason.encode!(%{"version" => 1, "run" => %{"models" => %{"init" => "opus"}}})
             )

    assert inspect(violations) =~ "run.models.init"
    assert inspect(violations) =~ "unknown"
    refute "run.models.init" in RunDefaults.keys()
  end
end
