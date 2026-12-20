defmodule Autonomous.Store.MigrationV13Test do
  use Autonomous.StoreCase, async: false

  alias Autonomous.Feature
  alias Autonomous.Store.{Export, Migrations, Query, Records, Schema}

  @repo "o:bugfix-store"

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
        phase: :assess,
        ordinal: 1,
        step: 1,
        label: "assess",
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

  # The input `Autonomous.export_run/3` builds, plus each feature's checkpoint.
  defp export({repo, run_id} = run_key) do
    {:ok, detail} = Query.run(run_key)

    features =
      for f <- detail.features do
        {:ok, checkpoint} = Query.checkpoint(run_key, f.feature_id)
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

  test "the v13 migration is registered and appended its attribute to three tables" do
    assert {13, description, fun} = List.keyfind(Migrations.all(), 13, 0)
    assert description == "append feature workflow and bugfix attempt"
    assert is_function(fun, 0)

    assert :workflow in Schema.table(:speckit_feature_run).attributes
    assert List.last(Schema.table(:speckit_phase_attempt).attributes) == :bugfix_attempt
    assert :bugfix_attempt in Schema.table(:speckit_checkpoint).attributes

    assert %Records.FeatureRun{}.workflow == nil
    assert %Records.PhaseAttempt{}.bugfix_attempt == nil
    assert %Records.Checkpoint{}.bugfix_attempt == nil
  end

  test "a v12 tuple plus a trailing nil decodes on each of the three tables" do
    for {table, module, field} <- [
          {:speckit_feature_run, Records.FeatureRun, :workflow},
          {:speckit_phase_attempt, Records.PhaseAttempt, :bugfix_attempt},
          {:speckit_checkpoint, Records.Checkpoint, :bugfix_attempt}
        ] do
      # Attributes later migrations appended (v14) are not part of the v13 tuple.
      later = [:bugfix_outcomes, :verify_after_merge, :bugfix_refix]
      v13 = Schema.table(table).attributes -- later
      v12 = v13 -- [field]
      tuple = List.to_tuple([table | Enum.map(v12, fn _ -> nil end)])
      migrated = Tuple.insert_at(tuple, tuple_size(tuple), nil)

      # ...plus the v14 trailing nils, so the tuple is what the current schema decodes.
      current =
        Enum.reduce(later, migrated, fn name, t ->
          if name in Schema.table(table).attributes,
            do: Tuple.insert_at(t, tuple_size(t), nil),
            else: t
        end)

      assert {:ok, %^module{} = record} = Records.decode(table, current)
      assert Map.fetch!(record, field) == nil
      assert {:error, {:damaged, _, _}} = Records.decode(table, tuple)
    end
  end

  test "a bugfix feature, its attempts and its checkpoint are recorded" do
    run_key = open([feature(%{workflow: :bugfix})])

    :ok =
      Writer.record_phase_attempt(run_key, %{
        attempt: attempt(%{bugfix_attempt: 2}),
        checkpoint: %{
          phase: :review,
          last_completed_phase: :assess,
          status: :in_progress,
          bugfix_attempt: 2
        }
      })

    {repo, run_id} = run_key

    assert read(:speckit_feature_run, {repo, run_id, "001"}).workflow == :bugfix
    assert read(:speckit_phase_attempt, {repo, run_id, "001", :assess, 1}).bugfix_attempt == 2
    assert {:ok, %{bugfix_attempt: 2, phase: :review}} = Query.checkpoint(run_key, "001")

    assert {:ok, %{features: [%{workflow: :bugfix}]}} = Query.run(run_key)
  end

  test "a spec-driven feature stores no workflow and reads as :sdd" do
    run_key = open([feature(%{})])
    :ok = Writer.record_phase_attempt(run_key, %{attempt: attempt(%{phase: :specify})})
    {repo, run_id} = run_key

    assert read(:speckit_feature_run, {repo, run_id, "001"}).workflow == nil
    assert read(:speckit_phase_attempt, {repo, run_id, "001", :specify, 1}).bugfix_attempt == nil
    assert {:ok, %{features: [%{workflow: :sdd}]}} = Query.run(run_key)
  end

  test "add_features/2 carries the workflow" do
    run_key = open([])
    :ok = Writer.add_features(run_key, [feature(%{workflow: :bugfix})])
    {repo, run_id} = run_key

    assert read(:speckit_feature_run, {repo, run_id, "001"}).workflow == :bugfix
  end

  test "an export names the workflow and attempt only where they apply" do
    for {workflow, attempt_number} <- [{:bugfix, 2}, {:sdd, nil}] do
      run_key = open([feature(%{workflow: workflow})])

      :ok =
        Writer.record_phase_attempt(run_key, %{
          attempt: attempt(%{bugfix_attempt: attempt_number}),
          checkpoint: %{
            phase: :assess,
            last_completed_phase: :assess,
            status: :in_progress,
            bugfix_attempt: attempt_number
          }
        })

      doc = export(run_key)
      [exported] = doc["run"]["features"]
      [phase_attempt] = exported["phase_attempts"]

      assert exported["workflow"] == if(workflow == :bugfix, do: "bugfix")
      assert Map.has_key?(exported, "workflow") == (workflow == :bugfix)
      assert phase_attempt["bugfix_attempt"] == attempt_number
      assert Map.has_key?(phase_attempt, "bugfix_attempt") == (attempt_number != nil)
      assert Map.has_key?(exported["checkpoint"], "bugfix_attempt") == (attempt_number != nil)
    end
  end
end
