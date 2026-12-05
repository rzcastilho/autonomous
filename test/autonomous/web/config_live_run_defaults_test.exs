defmodule Autonomous.Web.ConfigLiveRunDefaultsTest do
  @moduledoc "Configuration `run defaults` group (feature 059, contracts/console-sources.md)."
  # Mutates app env.
  use Autonomous.StoreCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Autonomous.RunDefaults

  @endpoint Autonomous.Web.Endpoint

  @keys ~w(plan_stack models auto_remediation auto_remediation_threshold
           auto_remediation_attempt_limit auto_remediation_model
           auto_remediation_exhaustion_policy interactive_clarify clarify_answer_timeout_s
           clarify_max_rounds phase_timeout implement_chunk_timeout_per_task
           run_defaults_raw run_defaults models_live_edited)a

  setup do
    saved = Map.new(@keys, &{&1, Application.fetch_env(:autonomous, &1)})

    on_exit(fn ->
      for {key, value} <- saved do
        case value do
          {:ok, v} -> Application.put_env(:autonomous, key, v)
          :error -> Application.delete_env(:autonomous, key)
        end
      end
    end)

    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end

  test "shows the built-in defaults when the target declares nothing", %{conn: conn} do
    {:ok, view, html} = live(conn, "/config")

    assert has_element?(view, "[data-run-defaults]")
    assert has_element?(view, ~s([data-run-default="run.plan_stack"]), "none")

    assert has_element?(
             view,
             ~s([data-run-default="run.analyze.auto_remediation_attempt_limit"]),
             "2"
           )

    assert has_element?(view, ~s([data-run-default="run.limits.phase_timeout_min"]), "50")

    assert has_element?(
             view,
             ~s([data-run-default="run.limits.implement_chunk_timeout_per_task_min"]),
             "4"
           )

    assert html =~ "edits apply after restart"
  end

  test "shows the values the file declared", %{conn: conn} do
    raw =
      Jason.encode!(%{
        "version" => 1,
        "run" => %{
          "plan_stack" => ["Python 3", "pytest"],
          "analyze" => %{"auto_remediation_threshold" => "critical"},
          "clarify" => %{"interactive" => true, "max_rounds" => 2},
          "limits" => %{"phase_timeout_min" => 30}
        }
      })

    Application.put_env(:autonomous, :run_defaults_raw, raw)
    RunDefaults.boot!()

    {:ok, view, _html} = live(conn, "/config")

    assert has_element?(view, ~s([data-run-default="run.plan_stack"]), "Python 3, pytest")

    assert has_element?(
             view,
             ~s([data-run-default="run.analyze.auto_remediation_threshold"]),
             "critical"
           )

    assert has_element?(view, ~s([data-run-default="run.clarify.interactive"]), "true")
    assert has_element?(view, ~s([data-run-default="run.clarify.max_rounds"]), "2")
    assert has_element?(view, ~s([data-run-default="run.limits.phase_timeout_min"]), "30")
  end

  describe "source labels (059 US4)" do
    test "values the file declares are file, the rest default", %{conn: conn} do
      raw =
        Jason.encode!(%{
          "version" => 1,
          "run" => %{"limits" => %{"phase_timeout_min" => 30}}
        })

      Application.put_env(:autonomous, :run_defaults_raw, raw)
      RunDefaults.boot!()

      {:ok, view, _html} = live(conn, "/config")

      assert has_element?(
               view,
               ~s([data-run-default="run.limits.phase_timeout_min"][data-source="file"]),
               "file"
             )

      assert has_element?(
               view,
               ~s([data-run-default="run.limits.implement_chunk_timeout_per_task_min"][data-source="default"]),
               "default"
             )

      refute has_element?(view, ~s([data-run-defaults] [data-source="run_option"]))
      refute has_element?(view, ~s([data-run-defaults] [data-source="recorded"]))
    end

    test "a file value equal to the built-in default is still file", %{conn: conn} do
      raw =
        Jason.encode!(%{
          "version" => 1,
          "run" => %{"limits" => %{"implement_chunk_timeout_per_task_min" => 4}}
        })

      Application.put_env(:autonomous, :run_defaults_raw, raw)
      RunDefaults.boot!()

      {:ok, view, _html} = live(conn, "/config")

      assert has_element?(
               view,
               ~s([data-run-default="run.limits.implement_chunk_timeout_per_task_min"][data-source="file"])
             )
    end

    test "model chips: file, default, then live edit after an apply, re-rendered", %{conn: conn} do
      Application.delete_env(:autonomous, :models_live_edited)

      Application.put_env(
        :autonomous,
        :run_defaults_raw,
        Jason.encode!(%{"version" => 1, "run" => %{"models" => %{"plan" => "opus"}}})
      )

      RunDefaults.boot!()

      {:ok, view, _html} = live(conn, "/config")

      assert has_element?(view, ~s([data-model-source="plan"][data-source="file"]), "file")
      assert has_element?(view, ~s([data-model-source="tasks"][data-source="default"]), "default")

      new_model = if Autonomous.Config.model_for(:plan) == "opus", do: "sonnet", else: "opus"

      view
      |> form("#config-form", %{"model_plan" => new_model})
      |> render_submit()

      assert has_element?(
               view,
               ~s([data-model-source="plan"][data-source="live_edit"]),
               "live edit"
             )

      assert has_element?(view, ~s([data-model-source="tasks"][data-source="default"]))
    end
  end
end
