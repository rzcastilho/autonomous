defmodule Autonomous.ConversationIsolationTest do
  # SC-004 / FR-005: capture and viewing never change a session. The same
  # scripted session runs with no viewer, a never-reading viewer and a killed
  # recorder; its outcome, result and gate signals are identical.
  use ExUnit.Case, async: false

  alias Autonomous.{Conversation, FakeAcp, Feature, Layout}
  alias Autonomous.Actions.RunFeaturePhase

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    # Paced steps (the old `delay_ms`) so a watcher/killer can act mid-session; the same
    # scenario serves every run so the outcomes are comparable.
    pause = %{sleep_ms: 40}

    FakeAcp.configure(%{
      sessions: [
        %{
          steps: [
            %{thought: "plan"},
            pause,
            %{tool_call: %{id: "t1", name: "Read", kind: "read", input: %{file_path: "x"}}},
            pause,
            %{tool_result: %{id: "t1", status: "completed", output: "ok"}},
            pause,
            %{text: "done"},
            pause,
            %{usage: %{cost: 0.01}}
          ],
          stop_reason: "end_turn"
        }
      ]
    })

    on_exit(&FakeAcp.reset/0)

    state = %{
      feature: %Feature{id: "001", number: 1, slug: "s", path: "p.md"},
      worktree: nil,
      layout: %Layout{worktree_root: root, transcript_root: root, in_repo_rel: "docs/breakdown"},
      run_key: {"o:repo", "r000001"},
      ledger: nil,
      session_id: nil,
      history: [],
      cost_total: 0.0,
      phase: :clarify,
      resume_phase: nil,
      resume_prompt: nil,
      last_signals: %{},
      conversations: []
    }

    %{state: state}
  end

  defp run(state), do: RunFeaturePhase.run(%{phase: :clarify}, %{agent: %{state: state}})

  # session_id is left out: the harness mints a fresh id per launched session.
  defp outcome({:ok, update}),
    do: Map.take(update, [:last_outcome, :last_signals, :cost_total])

  test "zero viewers, a never-reading viewer and a killed recorder give the same outcome", %{
    state: state
  } do
    baseline = run(state)
    assert {:ok, %{last_outcome: :ok, conversations: [%{status: :captured}]}} = baseline

    # A subscriber that never reads its mailbox.
    stuck = spawn(fn -> Process.sleep(:infinity) end)

    watcher =
      Task.async(fn ->
        wait_for_session()
        [%{conversation_id: id}] = Conversation.in_flight(nil)
        Phoenix.PubSub.subscribe(Autonomous.PubSub, "conversation:" <> id)
        :ok
      end)

    viewed = run(state)
    Task.await(watcher)
    Process.exit(stuck, :kill)

    assert outcome(viewed) == outcome(baseline)
    assert {:ok, %{conversations: [%{status: :captured}]}} = viewed

    # Recorder killed mid-session.
    killer =
      Task.async(fn ->
        wait_for_session()
        [%{conversation_id: id}] = Conversation.in_flight(nil)
        wait_for_entries(id, 3)
        [{pid, _}] = Registry.lookup(Autonomous.ConversationRegistry, id)
        Process.exit(pid, :kill)
      end)

    killed = run(state)
    Task.await(killer)

    assert outcome(killed) == outcome(baseline)
    assert {:ok, %{conversations: [%{status: :partial, reason: :recorder_down}]}} = killed
  end

  defp wait_for_entries(id, n) do
    Enum.reduce_while(1..400, nil, fn _, _ ->
      case Conversation.catch_up(id) do
        {:ok, entries, _, _} when length(entries) >= n -> {:halt, :ok}
        _ -> Process.sleep(2) && {:cont, nil}
      end
    end)
  end

  defp wait_for_session do
    Enum.reduce_while(1..400, nil, fn _, _ ->
      if Conversation.in_flight(nil) == [],
        do:
          (
            Process.sleep(2)
            {:cont, nil}
          ),
        else: {:halt, :ok}
    end)
  end
end
