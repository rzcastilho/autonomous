defmodule Autonomous.HarnessRunValidationTest do
  @moduledoc """
  Feature 066, US2 (T030, T031): a wrong `[run.harness]` / routed-model declaration is refused
  with every violation at once, identically by the host validator (`target_file.py check`) and
  the orchestrator decoder (`RunDefaults.decode/1`). The stub harness (test-only, accepts
  `fast`, `deep` and `stub-[a-z0-9-]+`) is the second harness; Claude accepts `opus`, `sonnet`.
  """
  use Autonomous.TargetFileCase, async: true

  alias Autonomous.RunDefaults

  @stub_dirs Path.expand("../support/harnesses", __DIR__)
  @env [{"AUTONOMOUS_HARNESS_DIRS", @stub_dirs}]

  defp host(repo, toml) do
    write_target_file(repo, toml)
    {status, out} = run_target_file(repo, env: @env)
    {if(status == 0, do: :ok, else: :error), out}
  end

  defp orchestrator(json) do
    case RunDefaults.decode(Jason.encode!(%{"version" => 1, "run" => json})) do
      {:ok, _} -> :ok
      {:error, vs} -> {:error, vs}
    end
  end

  # {name, toml, run-as-json, accepted?}
  @cases [
    {"route to a harness that accepts the model",
     "[run.harness]\nimplement = \"stub\"\n[run.models]\nimplement = \"stub-impl-2\"\n",
     %{"harness" => %{"implement" => "stub"}, "models" => %{"implement" => "stub-impl-2"}}, true},
    {"alias of the routed harness",
     "[run.harness]\nimplement = \"stub\"\n[run.models]\nimplement = \"fast\"\n",
     %{"harness" => %{"implement" => "stub"}, "models" => %{"implement" => "fast"}}, true},
    {"model of another harness under a route",
     "[run.harness]\nimplement = \"stub\"\n[run.models]\nimplement = \"opus\"\n",
     %{"harness" => %{"implement" => "stub"}, "models" => %{"implement" => "opus"}}, false},
    {"the default route moves every key",
     "[run.harness]\ndefault = \"stub\"\n[run.models]\nspecify = \"sonnet\"\n",
     %{"harness" => %{"default" => "stub"}, "models" => %{"specify" => "sonnet"}}, false},
    {"a per-key route overrides the default route",
     "[run.harness]\ndefault = \"stub\"\nspecify = \"claude\"\n[run.models]\nspecify = \"sonnet\"\n",
     %{
       "harness" => %{"default" => "stub", "specify" => "claude"},
       "models" => %{"specify" => "sonnet"}
     }, true},
    {"an unrouted key keeps the built-in default",
     "[run.harness]\nimplement = \"stub\"\n[run.models]\nplan = \"opus\"\n",
     %{"harness" => %{"implement" => "stub"}, "models" => %{"plan" => "opus"}}, true},
    {"auto-remediation model against its own route",
     "[run.harness]\nauto_remediation = \"stub\"\n[run.analyze]\nauto_remediation_model = \"opus\"\n",
     %{
       "harness" => %{"auto_remediation" => "stub"},
       "analyze" => %{"auto_remediation_model" => "opus"}
     }, false},
    {"auto-remediation model accepted by its route",
     "[run.harness]\nauto_remediation = \"stub\"\n[run.analyze]\nauto_remediation_model = \"deep\"\n",
     %{
       "harness" => %{"auto_remediation" => "stub"},
       "analyze" => %{"auto_remediation_model" => "deep"}
     }, true},
    {"auto-remediation model is not moved by the analyze route",
     "[run.harness]\nanalyze = \"stub\"\n[run.analyze]\nauto_remediation_model = \"opus\"\n",
     %{
       "harness" => %{"analyze" => "stub"},
       "analyze" => %{"auto_remediation_model" => "opus"}
     }, true},
    {"unknown harness name", "[run.harness]\nplan = \"nope\"\n",
     %{"harness" => %{"plan" => "nope"}}, false},
    {"non-string route", "[run.harness]\nplan = 3\n", %{"harness" => %{"plan" => 3}}, false},
    {"unknown key", "[run.harness]\nbogus = \"claude\"\n", %{"harness" => %{"bogus" => "claude"}},
     false},
    {"init is not routable", "[run.harness]\ninit = \"claude\"\n",
     %{"harness" => %{"init" => "claude"}}, false},
    {"harness is not a table", "[run]\nharness = \"claude\"\n", %{"harness" => "claude"}, false}
  ]

  for {name, toml, json, accepted} <- @cases do
    test "host and orchestrator agree: #{name}", %{repo: repo} do
      {host, _out} = host(repo, "version = 1\n" <> unquote(toml))
      expected = if unquote(accepted), do: :ok, else: :error

      orch =
        case orchestrator(unquote(Macro.escape(json))) do
          :ok -> :ok
          {:error, _} -> :error
        end

      assert {host, orch} == {expected, expected}
    end
  end

  describe "reason texts" do
    test "a model the routed harness refuses names the harness and its rule", %{repo: repo} do
      {:error, out} =
        host(
          repo,
          "version = 1\n[run.harness]\nimplement = \"stub\"\n[run.models]\nimplement = \"opus\"\n"
        )

      assert out =~
               "run.models.implement: is not accepted by harness stub (one of fast, deep or matching stub-[a-z0-9-]+)"

      assert {:error, vs} =
               orchestrator(%{
                 "harness" => %{"implement" => "stub"},
                 "models" => %{"implement" => "opus"}
               })

      assert [{"run.models.implement", "opus", reason}] = vs

      assert reason ==
               "is not accepted by harness stub (one of fast, deep or matching stub-[a-z0-9-]+)"
    end

    test "the auto-remediation model is checked against run.harness.auto_remediation", %{
      repo: repo
    } do
      {:error, out} =
        host(
          repo,
          "version = 1\n[run.harness]\nauto_remediation = \"stub\"\n" <>
            "[run.analyze]\nauto_remediation_model = \"sonnet\"\n"
        )

      assert out =~ "run.analyze.auto_remediation_model: is not accepted by harness stub ("
    end

    test "Claude-only keeps the 065 text", %{repo: repo} do
      {:error, out} = host(repo, "version = 1\n[run.models]\nimplement = \"haiku\"\n")
      assert out =~ "run.models.implement: must be one of opus, sonnet"

      assert {:error, [{"run.models.implement", "haiku", "is not one of opus, sonnet"}]} =
               orchestrator(%{"models" => %{"implement" => "haiku"}})
    end

    test "every violation is collected in one block, with the closing line", %{repo: repo} do
      {:error, out} =
        host(
          repo,
          """
          version = 1
          [run.harness]
          plan = "nope"
          init = "claude"
          implement = "stub"
          [run.models]
          implement = "opus"
          """
        )

      assert out =~ "3 problems"
      assert out =~ "run.harness.plan: is not one of claude, stub"
      assert out =~ "run.harness.init: is not routable"
      assert out =~ "run.models.implement: is not accepted by harness stub"
      assert out =~ "nothing was started; fix .autonomous.toml and retry"
    end
  end

  test "Report renders the run-option refusal with every violation" do
    {:error, vs} = Autonomous.HarnessRoute.parse_option(plan: "nope", init: "claude")
    text = Autonomous.Report.format_reason({:run_harness_invalid, vs})

    assert text =~ "nothing was started"
    assert text =~ "run.harness.plan: \"nope\" is not one of"
    assert text =~ "run.harness.init: \"claude\" is not routable"
  end
end
