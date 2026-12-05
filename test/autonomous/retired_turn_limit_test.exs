defmodule Autonomous.RetiredTurnLimitTest do
  @moduledoc """
  Feature 065, US5: the per-session turn limit is retired. The v3 harness has no turn cap, so a
  setting that names one is refused on every surface instead of being passed along to be
  ignored (FR-011); the chunk deadline is the bound. Pre-065 records that carry it still load.
  """
  # Mutates app env.
  use ExUnit.Case, async: false

  alias Autonomous.{Config, RunDefaults}
  alias Autonomous.Web.RunSettingsView

  setup do
    saved = Application.fetch_env(:autonomous, :implement_max_turns)
    raw = Application.fetch_env(:autonomous, :run_defaults_raw)

    on_exit(fn ->
      restore(:implement_max_turns, saved)
      restore(:run_defaults_raw, raw)
    end)

    Application.delete_env(:autonomous, :implement_max_turns)
    Application.delete_env(:autonomous, :run_defaults_raw)
    :ok
  end

  defp restore(key, {:ok, v}), do: Application.put_env(:autonomous, key, v)
  defp restore(key, :error), do: Application.delete_env(:autonomous, key)

  defp doc(run), do: Jason.encode!(%{"version" => 1, "run" => run})

  test "no accessor reads the retired key" do
    refute function_exported?(Config, :implement_max_turns, 0)
  end

  test "app env :implement_max_turns set at boot raises naming the key" do
    Application.put_env(:autonomous, :implement_max_turns, 200)

    error = assert_raise RunDefaults.InvalidError, fn -> RunDefaults.boot!() end
    assert error.message =~ "implement_max_turns"
    assert error.message =~ "retired (065)"
  end

  test "boot without the key is unchanged" do
    assert RunDefaults.boot!() == :ok
  end

  test "RunDefaults.decode/1 refuses run.limits.implement_max_turns, naming it and the deadline" do
    assert {:error, violations} =
             RunDefaults.decode(doc(%{"limits" => %{"implement_max_turns" => 50}}))

    assert [{"run.limits.implement_max_turns", 50, reason}] = violations
    assert reason =~ "retired (065)"
    assert reason =~ "implement_chunk_timeout_per_task_min"
  end

  test "the file snapshot cannot reach app env through boot" do
    Application.put_env(
      :autonomous,
      :run_defaults_raw,
      doc(%{"limits" => %{"implement_max_turns" => 50}})
    )

    assert_raise RunDefaults.InvalidError, fn -> RunDefaults.boot!() end
    assert Application.get_env(:autonomous, :implement_max_turns) == nil
  end

  test "the key is not one of the run-default keys" do
    refute "run.limits.implement_max_turns" in RunDefaults.keys()
  end

  test "a pre-065 settings record carrying the key still renders, without the key" do
    rows = RunSettingsView.rows(%{"pr_base" => "main", "implement_max_turns" => 200})

    assert rows == [{"pr_base", "main"}]
  end
end
