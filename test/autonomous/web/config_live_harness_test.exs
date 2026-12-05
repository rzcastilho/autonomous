defmodule Autonomous.Web.ConfigLiveHarnessTest do
  @moduledoc "Configuration harness routing rows and per-harness model options (feature 066 US5)."
  # Mutates app env.
  use Autonomous.StoreCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Autonomous.{HarnessRoute, RunDefaults}

  @endpoint Autonomous.Web.Endpoint

  @keys ~w(models harness_default harness_routes run_defaults_raw run_defaults models_live_edited
           plan_stack auto_remediation_model)a

  setup do
    saved = Map.new(@keys, &{&1, Application.fetch_env(:autonomous, &1)})

    # Explicit models would pin every phase to one value across harnesses; the page under test
    # shows each routed harness's own defaults.
    Application.put_env(:autonomous, :models, %{})
    Application.delete_env(:autonomous, :run_defaults)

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

  defp declare(run) do
    Application.put_env(
      :autonomous,
      :run_defaults_raw,
      Jason.encode!(%{"version" => 1, "run" => run})
    )

    RunDefaults.boot!()
  end

  test "no routes: every key shows Claude Code with source default, Claude-only model options",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, "/config")

    for key <- HarnessRoute.routable_keys() do
      assert has_element?(
               view,
               ~s([data-harness-route="#{key}"][data-harness="claude"]),
               "Claude Code"
             )
    end

    refute has_element?(view, ~s([data-harness-route] [data-source="file"]))
    assert has_element?(view, ~s([data-harness-route="implement"] [data-source="default"]))

    assert has_element?(view, ~s(input[name="model_implement"][value="sonnet"]))
    assert has_element?(view, ~s(input[name="model_implement"][value="opus"]))
    refute has_element?(view, ~s(input[name="model_implement"][value="fast"]))
  end

  test "a file route shows its harness with source file; unrouted keys stay default",
       %{conn: conn} do
    declare(%{"harness" => %{"implement" => "stub"}})

    {:ok, view, _html} = live(conn, "/config")

    assert has_element?(
             view,
             ~s([data-harness-route="implement"][data-harness="stub"]),
             "Stub Harness"
           )

    assert has_element?(view, ~s([data-harness-route="implement"] [data-source="file"]), "file")
    assert has_element?(view, ~s([data-harness-route="plan"][data-harness="claude"]))
    assert has_element?(view, ~s([data-harness-route="plan"] [data-source="default"]))
  end

  test "the model options of a phase are those of its routed harness", %{conn: conn} do
    declare(%{"harness" => %{"implement" => "stub"}})

    {:ok, view, _html} = live(conn, "/config")

    assert has_element?(view, ~s(input[name="model_implement"][value="fast"]))
    assert has_element?(view, ~s(input[name="model_implement"][value="deep"]))
    refute has_element?(view, ~s(input[name="model_implement"][value="opus"]))

    # another phase keeps Claude's
    assert has_element?(view, ~s(input[name="model_plan"][value="opus"]))
    refute has_element?(view, ~s(input[name="model_plan"][value="fast"]))
  end

  test "run.harness.default routes every key and is labelled file", %{conn: conn} do
    declare(%{"harness" => %{"default" => "stub"}})

    {:ok, view, _html} = live(conn, "/config")

    for key <- HarnessRoute.routable_keys() do
      assert has_element?(view, ~s([data-harness-route="#{key}"][data-harness="stub"]))
      assert has_element?(view, ~s([data-harness-route="#{key}"] [data-source="file"]))
    end
  end
end
