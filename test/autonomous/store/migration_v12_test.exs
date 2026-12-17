defmodule Autonomous.Store.MigrationV12Test do
  use Autonomous.StoreCase, async: false

  alias Autonomous.HarnessCatalog
  alias Autonomous.Store.{Export, Migrations, Records, Schema}

  @repo "o:harness-store"

  defp attempt(overrides) do
    now = DateTime.utc_now()

    Map.merge(
      %{
        feature_id: "001",
        phase: :specify,
        ordinal: 1,
        step: 1,
        label: "specify",
        started_at: now,
        ended_at: now,
        duration_ms: 1,
        outcome: :ok,
        model: "sonnet",
        cost_usd: 0.0,
        cost_kind: :estimate
      },
      overrides
    )
  end

  defp read_attempt(run_key, phase) do
    {repo, run_id} = run_key
    id = {repo, run_id, "001", phase, 1}
    {:ok, [tuple]} = Mnesia.transaction(fn -> Mnesia.read(:speckit_phase_attempt, id) end)
    {:ok, record} = Records.decode(:speckit_phase_attempt, tuple)
    record
  end

  test "the v12 migration is registered and harness precedes the 070 column" do
    assert {12, description, fun} = List.keyfind(Migrations.all(), 12, 0)
    assert description =~ "speckit_phase_attempt.harness"
    assert is_function(fun, 0)

    assert [:harness, :bugfix_attempt] =
             Enum.take(Schema.table(:speckit_phase_attempt).attributes, -2)

    assert %Records.PhaseAttempt{}.harness == nil
  end

  test "a v11 tuple plus a trailing nil decodes as a pre-066 attempt read as the default harness" do
    v11 = Schema.table(:speckit_phase_attempt).attributes -- [:harness, :bugfix_attempt]

    tuple =
      List.to_tuple([
        :speckit_phase_attempt
        | Enum.map(v11, fn
            :attempt_id -> {@repo, "r1", "001", :plan, 1}
            :run_key -> {@repo, "r1"}
            :feature_key -> {@repo, "r1", "001"}
            :phase -> :plan
            :ordinal -> 1
            :step -> 1
            :label -> "plan"
            :outcome -> :ok
            :cost_kind -> :actual
            _ -> nil
          end)
      ])

    # Migration 12's nil, then migration 13's.
    migrated =
      tuple
      |> Tuple.insert_at(tuple_size(tuple), nil)
      |> then(&Tuple.insert_at(&1, tuple_size(&1), nil))

    assert {:ok, %Records.PhaseAttempt{harness: nil} = record} =
             Records.decode(:speckit_phase_attempt, migrated)

    assert Records.PhaseAttempt.harness(record) == HarnessCatalog.default_name()

    assert {:error, {:damaged, _, _}} = Records.decode(:speckit_phase_attempt, tuple)
  end

  test "an attempt records its harness; omitting it stores nil" do
    {:ok, run_id} =
      Writer.open_run(@repo, %{features: [], settings: %{}, scope: :ad_hoc, layout: %{}})

    run_key = {@repo, run_id}

    :ok =
      Writer.record_phase_attempt(run_key, %{
        attempt: attempt(%{phase: :specify, harness: "stub"})
      })

    :ok = Writer.record_phase_attempt(run_key, %{attempt: attempt(%{phase: :plan})})

    assert %{harness: "stub"} = stub = read_attempt(run_key, :specify)
    assert Records.PhaseAttempt.harness(stub) == "stub"

    legacy = read_attempt(run_key, :plan)
    assert legacy.harness == nil
    assert Records.PhaseAttempt.harness(legacy) == HarnessCatalog.default_name()
  end

  test "export carries harness per attempt, nil read as the default" do
    now = ~U[2026-12-01 10:00:00Z]

    attempt_struct = fn harness ->
      %Records.PhaseAttempt{
        attempt_id: {@repo, "r000001", "001", :plan, 1},
        run_key: {@repo, "r000001"},
        feature_key: {@repo, "r000001", "001"},
        phase: :plan,
        ordinal: 1,
        step: 2,
        label: "plan",
        started_at: now,
        ended_at: now,
        duration_ms: 1,
        outcome: :ok,
        model: "opus",
        cost_usd: 0.1,
        cost_kind: :actual,
        harness: harness
      }
    end

    document = fn harness ->
      input = %{
        exported_at: now,
        app_version: "0.0.0",
        schema_version: Migrations.current_version(),
        repo_id: @repo,
        origin: nil,
        run: %{
          run_id: "r000001",
          state: :completed,
          outcome: :done,
          started_at: now,
          ended_at: now,
          duration_ms: 1,
          spend_usd: 0.0,
          record_complete?: true,
          halt_reason: nil,
          stopped_by: nil,
          stopped_reason: nil,
          scope: :ad_hoc,
          superseded_by: nil
        },
        settings: %{},
        amendments: [],
        cost_entries: [],
        features: [
          %{
            feature_id: "001",
            slug: "a",
            path: "specs/001-a",
            number: 1,
            group: :backlog,
            created_at: nil,
            status: :done,
            terminal_reason: nil,
            branch: nil,
            worktree_path: nil,
            pr_description: nil,
            checkpoint: nil,
            escalations: [],
            remediation_attempts: [],
            phase_attempts: [%{attempt: attempt_struct.(harness), transcript: nil}]
          }
        ]
      }

      doc = input |> Export.encode() |> IO.iodata_to_binary() |> Jason.decode!()
      [pa] = doc["run"]["features"] |> List.first() |> Map.get("phase_attempts")
      pa["harness"]
    end

    assert document.("stub") == "stub"
    assert document.(nil) == HarnessCatalog.default_name()
  end
end
