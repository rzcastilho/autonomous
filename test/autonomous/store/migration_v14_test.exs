defmodule Autonomous.Store.MigrationV14Test do
  use Autonomous.StoreCase, async: false

  alias Autonomous.Feature
  alias Autonomous.Store.{Export, Migrations, Query, Records, Schema}

  @repo "o:bugfix-routing-store"

  defp feature(overrides) do
    struct!(
      Feature,
      Map.merge(%{id: "001", number: 1, slug: "a", path: "specs/001-a.md"}, overrides)
    )
    |> Map.from_struct()
    |> Map.put(:feature_id, Map.get(overrides, :id, "001"))
    |> Map.put(:created_at, nil)
  end

  defp open(features) do
    {:ok, run_id} =
      Writer.open_run(@repo, %{features: features, settings: %{}, scope: :ad_hoc, layout: %{}})

    {@repo, run_id}
  end

  defp attempt(overrides) do
    now = DateTime.utc_now()

    Map.merge(
      %{
        feature_id: "001",
        phase: :test,
        ordinal: 1,
        step: 1,
        label: "test",
        started_at: now,
        ended_at: now,
        duration_ms: 1,
        outcome: :ok,
        model: "opus",
        cost_usd: 0.0,
        cost_kind: :estimate
      },
      overrides
    )
  end

  defp read(table, key) do
    {:ok, [tuple]} = Mnesia.transaction(fn -> Mnesia.read(table, key) end)
    {:ok, record} = Records.decode(table, tuple)
    record
  end

  defp outcome(attempt, refix, route, cause) do
    %{attempt: attempt, refix: refix, route: route, cause: cause, at: DateTime.utc_now()}
  end

  test "the v14 migration is registered and appends to two tables" do
    assert Migrations.current_version() == 14
    assert {14, description, fun} = List.keyfind(Migrations.all(), 14, 0)
    assert description =~ "bugfix outcomes"
    assert is_function(fun, 0)

    assert Enum.take(Schema.table(:speckit_feature_run).attributes, -2) ==
             [:bugfix_outcomes, :verify_after_merge]

    assert List.last(Schema.table(:speckit_checkpoint).attributes) == :bugfix_refix

    assert %Records.FeatureRun{}.bugfix_outcomes == nil
    assert %Records.FeatureRun{}.verify_after_merge == nil
    assert %Records.Checkpoint{}.bugfix_refix == nil
  end

  test "a v13 tuple plus trailing nils decodes on both tables" do
    for {table, module, appended} <- [
          {:speckit_feature_run, Records.FeatureRun, [:bugfix_outcomes, :verify_after_merge]},
          {:speckit_checkpoint, Records.Checkpoint, [:bugfix_refix]}
        ] do
      v13 = Schema.table(table).attributes -- appended
      tuple = List.to_tuple([table | Enum.map(v13, fn _ -> nil end)])

      migrated =
        Enum.reduce(appended, tuple, fn _, t -> Tuple.insert_at(t, tuple_size(t), nil) end)

      assert {:ok, %^module{} = record} = Records.decode(table, migrated)
      assert Enum.all?(appended, &(Map.fetch!(record, &1) == nil))
      assert {:error, {:damaged, _, _}} = Records.decode(table, tuple)
    end
  end

  test "a v13 feature reads no outcomes, no annotation and no re-fix" do
    run_key = open([feature(%{workflow: :bugfix})])
    :ok = Writer.record_phase_attempt(run_key, %{attempt: attempt(%{bugfix_attempt: 1})})
    {repo, run_id} = run_key

    assert read(:speckit_feature_run, {repo, run_id, "001"}).bugfix_outcomes == nil

    assert {:ok, %{features: [%{bugfix_outcomes: [], verify_after_merge: nil}]}} =
             Query.run(run_key)
  end

  test "a checkpoint carries its re-fix count and omits it from the export when none" do
    run_key = open([feature(%{workflow: :bugfix})])

    :ok =
      Writer.record_phase_attempt(run_key, %{
        attempt: attempt(%{bugfix_attempt: 1}),
        checkpoint: %{
          phase: :fix,
          last_completed_phase: :test,
          status: :in_progress,
          bugfix_attempt: 1,
          bugfix_refix: 1
        }
      })

    assert {:ok, %{bugfix_refix: 1, bugfix_attempt: 1}} = Query.checkpoint(run_key, "001")
  end

  test "outcomes append in order and dedupe on {attempt, refix}" do
    run_key = open([feature(%{workflow: :bugfix})])
    {repo, run_id} = run_key

    record = fn o ->
      Writer.record_phase_attempt(run_key, %{
        attempt: attempt(%{bugfix_attempt: o.attempt}),
        bugfix_outcome: o
      })
    end

    :ok = record.(outcome(1, 1, :refix, {:test_only, ["New tests"]}))
    :ok = record.(outcome(1, 0, :reassess, {:test, :partial, ["Regression"]}))
    # Re-written boundary: replaces, never duplicates.
    :ok = record.(outcome(1, 0, :reassess, {:test, :failed, ["Regression"]}))

    feature = read(:speckit_feature_run, {repo, run_id, "001"})

    assert [
             %{attempt: 1, refix: 1, route: :refix},
             %{attempt: 1, refix: 0, route: :reassess, cause: {:test, :failed, ["Regression"]}}
           ] = feature.bugfix_outcomes

    assert {:ok, %{features: [%{bugfix_outcomes: [_, _]}]}} = Query.run(run_key)
  end

  test "the verify-after-merge annotation is written with its boundary" do
    run_key = open([feature(%{workflow: :bugfix})])
    {repo, run_id} = run_key

    annotation = %{
      attempt: 1,
      checks: [%{check: "CI leg", category: :ci, subject: nil, reason: "runner only"}],
      at: DateTime.utc_now()
    }

    :ok =
      Writer.record_phase_attempt(run_key, %{
        attempt: attempt(%{bugfix_attempt: 1}),
        verify_after_merge: annotation
      })

    assert read(:speckit_feature_run, {repo, run_id, "001"}).verify_after_merge == annotation
  end

  test "a payload without the new keys leaves the fields untouched" do
    run_key = open([feature(%{workflow: :bugfix})])
    {repo, run_id} = run_key
    :ok = Writer.record_phase_attempt(run_key, %{attempt: attempt(%{})})
    feature = read(:speckit_feature_run, {repo, run_id, "001"})
    assert feature.bugfix_outcomes == nil
    assert feature.verify_after_merge == nil
  end

  test "an export carries outcomes, annotation and re-fix only where they exist" do
    run_key = open([feature(%{workflow: :bugfix}), feature(%{id: "002", number: 2, slug: "b"})])

    :ok =
      Writer.record_phase_attempt(run_key, %{
        attempt: attempt(%{bugfix_attempt: 1}),
        bugfix_outcome: outcome(1, 1, :refix, {:test_only, ["New tests"]}),
        checkpoint: %{
          phase: :fix,
          last_completed_phase: :test,
          status: :in_progress,
          bugfix_attempt: 1,
          bugfix_refix: 1
        }
      })

    doc = export(run_key)
    [f1, f2] = Enum.sort_by(doc["run"]["features"], & &1["feature_id"])

    assert [%{"attempt" => 1, "refix" => 1, "route" => "refix"}] = f1["bugfix_outcomes"]
    assert f1["checkpoint"]["bugfix_refix"] == 1
    refute Map.has_key?(f1, "verify_after_merge")
    refute Map.has_key?(f2, "bugfix_outcomes")
    refute Map.has_key?(f2, "verify_after_merge")
  end

  defp export({repo, run_id} = run_key) do
    {:ok, detail} = Query.run(run_key)

    features =
      for f <- detail.features do
        checkpoint =
          case Query.checkpoint(run_key, f.feature_id) do
            {:ok, checkpoint} -> checkpoint
            {:error, :absent} -> nil
          end

        attempts = Enum.map(f.phase_attempts, &%{attempt: &1, transcript: nil})
        Map.merge(f, %{checkpoint: checkpoint, phase_attempts: attempts})
      end

    %{
      exported_at: DateTime.utc_now(),
      app_version: "0.0.0",
      schema_version: Migrations.current_version(),
      repo_id: repo,
      origin: nil,
      run: Map.put(detail.run, :run_id, run_id),
      settings: detail.settings,
      sources: detail.sources,
      amendments: detail.amendments,
      cost_entries: detail.cost_entries,
      features: features
    }
    |> Export.encode()
    |> IO.iodata_to_binary()
    |> Jason.decode!()
  end
end
