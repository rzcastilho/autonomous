defmodule Autonomous.RunSources059Test do
  @moduledoc "059 (T029): a fresh run records where each recorded setting came from."
  use Autonomous.StoreCase, async: false

  alias Autonomous.{Config, Feature, RepoIdentity, RunDefaults}

  @env_keys [:run_defaults, :clarify_max_rounds, :plan_stack]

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

    :ok
  end

  defp run_fresh(opts) do
    me = self()
    feature = %Feature{id: "001", number: 1, slug: "f001", path: "001.md"}

    runner = fn f, notify -> notify.(f.id, :done, nil) end

    assert {:ok, pid} =
             Autonomous.run([features: [feature], runner: runner, owner: me] ++ opts)

    assert_receive {:run_complete, _}, 2_000
    if Process.alive?(pid), do: GenServer.stop(pid)

    {:ok, [summary | _]} = Store.runs(RepoIdentity.partition(Config.repo()))
    {:ok, detail} = Store.run(summary.key)
    detail
  end

  test "run_option, file and default are each recorded; pr_base/pr_remote get no entry" do
    {:ok, snapshot} =
      RunDefaults.decode(
        Jason.encode!(%{
          "version" => 1,
          "run" => %{"clarify" => %{"max_rounds" => 2}, "plan_stack" => ["Py"]}
        })
      )

    Application.put_env(:autonomous, :run_defaults, snapshot)
    Application.put_env(:autonomous, :clarify_max_rounds, 2)
    Application.put_env(:autonomous, :plan_stack, ["Py"])

    detail = run_fresh(auto_remediation_attempt_limit: 3)

    assert detail.sources["auto_remediation_attempt_limit"] == "run_option"
    assert detail.sources["clarify_max_rounds"] == "file"
    assert detail.sources["plan_stack"] == "file"
    assert detail.sources["auto_remediation_model"] == "default"
    refute Map.has_key?(detail.sources, "pr_base")
    refute Map.has_key?(detail.sources, "pr_remote")
    assert map_size(detail.sources) == 9
    assert detail.settings["auto_remediation_attempt_limit"] == 3
  end

  test "with no snapshot every unset key is default" do
    Application.delete_env(:autonomous, :run_defaults)
    detail = run_fresh([])
    assert Enum.all?(Map.values(detail.sources), &(&1 == "default"))
  end
end
