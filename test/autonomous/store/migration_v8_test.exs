defmodule Autonomous.Store.MigrationV8Test do
  use ExUnit.Case, async: true

  alias Autonomous.Store.{Migrations, Records, Schema}

  test "the v8 migration is registered" do
    assert {8, description, fun} = List.keyfind(Migrations.all(), 8, 0)
    assert description =~ "speckit_phase_attempt.conversations"
    assert is_function(fun, 0)
  end

  test "conversations precedes harness and defaults the struct to nil" do
    assert Schema.table(:speckit_phase_attempt).attributes |> Enum.take(-2) ==
             [:conversations, :harness]

    assert %Records.PhaseAttempt{}.conversations == nil
  end

  test "a v7 tuple plus a trailing nil decodes as a pre-040 attempt (conversations: nil)" do
    attrs = Schema.table(:speckit_phase_attempt).attributes
    v7 = Enum.reject(attrs, &(&1 in [:conversations, :harness]))

    tuple =
      List.to_tuple([
        :speckit_phase_attempt
        | Enum.map(v7, fn
            :attempt_id -> {"o:repo", "r1", "001", :plan, 1}
            :run_key -> {"o:repo", "r1"}
            :feature_key -> {"o:repo", "r1", "001"}
            :phase -> :plan
            :ordinal -> 1
            :step -> 1
            :label -> "plan"
            :outcome -> :ok
            :cost_kind -> :actual
            _ -> nil
          end)
      ])

    migrated =
      tuple
      |> Tuple.insert_at(tuple_size(tuple), nil)
      |> then(&Tuple.insert_at(&1, tuple_size(&1), nil))

    assert {:ok, %Records.PhaseAttempt{conversations: nil, phase: :plan}} =
             Records.decode(:speckit_phase_attempt, migrated)
  end

  test "a ConversationRef list round-trips through encode/decode" do
    ref = %Records.ConversationRef{
      conversation_id: "c",
      path: "p",
      status: :captured,
      entries: 3,
      bytes: 9,
      outcome: :completed
    }

    attempt = %Records.PhaseAttempt{
      attempt_id: {"o:repo", "r1", "001", :plan, 1},
      run_key: {"o:repo", "r1"},
      feature_key: {"o:repo", "r1", "001"},
      phase: :plan,
      ordinal: 1,
      conversations: [ref]
    }

    assert {:ok, ^attempt} =
             attempt |> Records.encode() |> then(&Records.decode(:speckit_phase_attempt, &1))
  end
end
