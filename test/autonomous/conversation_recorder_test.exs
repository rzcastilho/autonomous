defmodule Autonomous.ConversationRecorderTest do
  use ExUnit.Case, async: false

  alias Autonomous.{
    Conversation,
    ConversationEntry,
    ConversationEvents,
    ConversationFile,
    ConversationIdentity,
    FakeAcp,
    PhaseResult
  }

  alias Autonomous.Store.Records.ConversationRef
  alias Jido.Harness.RunRequest

  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    identity = %ConversationIdentity{
      repo_id: "o:repo",
      run_id: "r000001",
      feature_id: "001",
      phase: :clarify,
      ordinal: 1,
      kind: :phase,
      transcript_root: root
    }

    request =
      RunRequest.new!(%{
        prompt: "do the thing",
        model: "opus",
        metadata: %{"claude" => %{env: %{"A" => "b"}}}
      })

    %{identity: identity, request: request, root: root}
  end

  # A text run flushes before the next entry; each frame is a text then an approval so
  # one call is one `:text` entry.
  defp frame(text) do
    [ConversationEvents.text(text), ConversationEvents.permission("p", "Read", "approve")]
  end

  defp saved(root, ref) do
    {:ok, entries, :eof} =
      ConversationFile.page(ConversationFile.resolve(root, ref.path), 0, 100_000)

    entries
  end

  defp send_events(pid, events), do: ConversationEvents.feed(pid, List.flatten([events]))

  defp ok_result(sid \\ "sess-1"), do: %PhaseResult{status: :ok, session_id: sid, final_text: "x"}

  defp wait_for_entries(handle, n) do
    Enum.reduce_while(1..200, nil, fn _, _ ->
      {:ok, entries, _, _} = Conversation.catch_up(handle.conversation_id)

      if length(entries) >= n,
        do: {:halt, entries},
        else:
          (
            Process.sleep(5)
            {:cont, nil}
          )
    end)
  end

  test "open writes start with the prompt; close writes one :end and returns a captured ref",
       %{identity: identity, request: request, root: root} do
    assert {:ok, handle, req} = Conversation.open(identity, request)
    assert req == request

    send_events(handle.pid, [ConversationEvents.text("hello"), ConversationEvents.tool_call("t1")])

    wait_for_entries(handle, 3)

    assert [%{conversation_id: id}] = Conversation.in_flight("o:repo")
    assert id == handle.conversation_id

    assert %ConversationRef{
             status: :captured,
             reason: nil,
             entries: 4,
             outcome: :completed,
             session_id: "sess-1"
           } =
             ref = Conversation.close(handle, ok_result())

    assert Conversation.in_flight("o:repo") == []
    refute Process.alive?(handle.pid)

    path = ConversationFile.resolve(root, ref.path)
    assert {:ok, entries, :eof} = ConversationFile.page(path, 0, 100)
    assert Enum.map(entries, & &1.kind) == [:start, :text, :tool_call, :end]
    assert Enum.map(entries, & &1.seq) == [0, 1, 2, 3]
    assert File.stat!(path).size == ref.bytes
    assert hd(entries).body["prompt"] == "do the thing"
    assert hd(entries).body["model"] == "opus"
    assert List.last(entries).body["outcome"] == "completed"
    assert List.last(entries).body["status"] == "completed"
  end

  test "contiguous text deltas coalesce into one entry, flushed at close", %{
    identity: identity,
    request: request,
    root: root
  } do
    {:ok, handle, _} = Conversation.open(identity, request)

    send_events(handle.pid, [
      ConversationEvents.text("hel"),
      ConversationEvents.text("lo "),
      ConversationEvents.text("world"),
      ConversationEvents.thinking("hm"),
      ConversationEvents.text("tail")
    ])

    ref = Conversation.close(handle, ok_result())
    entries = saved(root, ref)

    assert Enum.map(entries, & &1.kind) == [:start, :text, :thinking, :text, :end]
    assert Enum.map(entries, & &1.body["text"]) == [nil, "hello world", "hm", "tail", nil]
  end

  test "the end entry sums tokens and cost the usage events reported", %{
    identity: identity,
    request: request,
    root: root
  } do
    {:ok, handle, _} = Conversation.open(identity, request)

    send_events(handle.pid, [
      ConversationEvents.usage(%{"input_tokens" => 10, "output_tokens" => 5, "cost_usd" => 0.5}),
      ConversationEvents.usage(%{"input_tokens" => 1, "output_tokens" => 2, "cost_usd" => 0.25})
    ])

    ref = Conversation.close(handle, ok_result())
    end_body = root |> saved(ref) |> List.last() |> Map.fetch!(:body)

    assert end_body["tokens"] == %{"input_tokens" => 11, "output_tokens" => 7}
    assert end_body["cost_usd"] == 0.75
    assert end_body["cost_kind"] == "reported"
  end

  test "an end entry with no usage carries no tokens or cost", %{
    identity: identity,
    request: request,
    root: root
  } do
    {:ok, handle, _} = Conversation.open(identity, request)
    ref = Conversation.close(handle, ok_result())
    end_body = root |> saved(ref) |> List.last() |> Map.fetch!(:body)

    refute Map.has_key?(end_body, "tokens")
    refute Map.has_key?(end_body, "cost_usd")
  end

  test "catch_up / entry serve the window; unknown id is :not_live / :not_found", %{
    identity: identity,
    request: request
  } do
    {:ok, handle, _} = Conversation.open(identity, request)
    send_events(handle.pid, [ConversationEvents.text("a"), ConversationEvents.tool_call("t1")])
    wait_for_entries(handle, 3)

    assert {:ok, [_, _, %ConversationEntry{seq: 2}], 2, false} =
             Conversation.catch_up(handle.conversation_id)

    assert {:ok, %{seq: 1, kind: :text}} = Conversation.entry(handle.conversation_id, 1)
    assert Conversation.entry(handle.conversation_id, 99) == :not_found

    Conversation.close(handle, ok_result())
    assert Conversation.catch_up(handle.conversation_id) == :not_live
    assert Conversation.entry("nope", 0) == :not_found
  end

  test "SC-006: subscribe → catch_up → apply seq > last_seq has no gap or dupe vs the saved file",
       %{identity: identity, request: request, root: root} do
    {:ok, handle, _} = Conversation.open(identity, request)
    id = handle.conversation_id

    for i <- 1..20, do: send_events(handle.pid, frame("pre #{i}"))
    Conversation.subscribe(id)
    {:ok, window, last_seq, _} = Conversation.catch_up(id)
    for i <- 1..20, do: send_events(handle.pid, frame("post #{i}"))

    ref = Conversation.close(handle, ok_result())

    live =
      Stream.repeatedly(fn ->
        receive do
          {:conversation, ^id, :entry, e} -> e
          {:conversation, ^id, :ended, _} -> :ended
        after
          500 -> :timeout
        end
      end)
      |> Enum.take_while(&match?(%ConversationEntry{}, &1))
      |> Enum.filter(&(&1.seq > last_seq))

    seen = window ++ live
    {:ok, saved, :eof} = ConversationFile.page(ConversationFile.resolve(root, ref.path), 0, 1000)
    assert Enum.map(seen, & &1.seq) == Enum.map(saved, & &1.seq) |> Enum.take(length(seen))
    assert Enum.map(seen, & &1.seq) == Enum.to_list(0..(length(seen) - 1))
    # the :end entry is written after the last broadcast frame we collected
    assert length(saved) - length(seen) <= 1
  end

  test "SC-008: every masked env value is absent from the window, broadcast and file",
       %{identity: identity, request: request, root: root} do
    secrets = %{
      "GH_TOKEN" => "ghp_supersecret1234",
      "CLAUDE_CODE_OAUTH_TOKEN" => "sk-ant-oat-secretsecret"
    }

    Enum.each(secrets, fn {k, v} -> System.put_env(k, v) end)
    on_exit(fn -> Enum.each(secrets, fn {k, _} -> System.delete_env(k) end) end)

    {:ok, handle, _} = Conversation.open(identity, request)
    id = handle.conversation_id
    Conversation.subscribe(id)

    echo = Enum.join(Map.values(secrets), " | ")

    send_events(handle.pid, ConversationEvents.tool_result("t", echo))

    ref = Conversation.close(handle, ok_result())

    assert_receive {:conversation, ^id, :entry, %{kind: :tool_result} = e}
    refute inspect(e) =~ "supersecret"
    refute inspect(e) =~ "secretsecret"
    assert e.body["output"] =~ "[masked:GH_TOKEN]"

    contents = File.read!(ConversationFile.resolve(root, ref.path))
    for v <- Map.values(secrets), do: refute(contents =~ v)
    assert contents =~ "[masked:CLAUDE_CODE_OAUTH_TOKEN]"
  end

  test "killing the recorder yields a :partial ref and never raises", %{
    identity: identity,
    request: request,
    root: root
  } do
    {:ok, handle, _} = Conversation.open(identity, request)
    send_events(handle.pid, frame("x"))
    wait_for_entries(handle, 3)
    ref = Process.monitor(handle.pid)
    Process.exit(handle.pid, :kill)
    assert_receive {:DOWN, ^ref, _, _, :killed}

    assert %ConversationRef{status: :partial, reason: :recorder_down, outcome: :completed} =
             closed = Conversation.close(handle, ok_result())

    assert closed.path =~ "conversations/r000001/001/"
    # the file holds what was written, with no :end entry
    {:ok, entries, :eof} =
      ConversationFile.page(ConversationFile.resolve(root, closed.path), 0, 100)

    refute Enum.any?(entries, &(&1.kind == :end))
  end

  test "unwritable transcript root → :not_captured and the request is unchanged", %{
    identity: identity,
    request: request,
    root: root
  } do
    blocker = Path.join(root, "blocker")
    File.write!(blocker, "a file, not a dir")
    identity = %{identity | transcript_root: blocker}

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:not_captured,
                %ConversationRef{status: :not_captured, reason: {:open_failed, _}} = ref, req} =
                 Conversation.open(identity, request)

        assert req == request
        assert Conversation.close({:not_captured, ref}, ok_result()) == ref
      end)

    assert log =~ "not fully captured"
  end

  test "bad identity and nil identity do not capture", %{request: request} do
    assert {:not_captured, %ConversationRef{reason: {:open_failed, {:bad_identity, :run_id}}},
            ^request} =
             Conversation.open(
               %ConversationIdentity{
                 run_id: "",
                 feature_id: "1",
                 phase: :a,
                 ordinal: 1,
                 transcript_root: "/x"
               },
               request
             )

    assert {:not_captured, nil, ^request} = Conversation.open(nil, request)
  end

  test "a file write error marks :partial while window and broadcast continue", %{
    identity: identity,
    request: request
  } do
    {:ok, handle, _} = Conversation.open(identity, request)
    id = handle.conversation_id
    Conversation.subscribe(id)
    # sabotage: close the file device under the recorder
    %{handle: %{io: io}} = :sys.get_state(handle.pid)
    File.close(io)

    send_events(handle.pid, frame("after failure"))
    assert_receive {:conversation, ^id, :entry, %{kind: :text}}
    assert {:ok, entries, _, _} = Conversation.catch_up(id)
    assert Enum.any?(entries, &(&1.kind == :text))

    assert %ConversationRef{status: :partial, reason: {:write_failed, _}} =
             Conversation.close(handle, ok_result())
  end

  test "two overlapping sessions never cross entries", %{identity: identity, request: request} do
    {:ok, a, _} = Conversation.open(identity, request)
    {:ok, b, _} = Conversation.open(%{identity | feature_id: "002"}, request)
    send_events(a.pid, frame("from A"))
    send_events(b.pid, frame("from B"))
    ea = wait_for_entries(a, 3)
    eb = wait_for_entries(b, 3)
    assert Enum.any?(ea, &(&1.body["text"] == "from A"))
    refute Enum.any?(ea, &(&1.body["text"] == "from B"))
    assert Enum.any?(eb, &(&1.body["text"] == "from B"))
    assert a.conversation_id != b.conversation_id
    Conversation.close(a, ok_result())
    Conversation.close(b, ok_result())
  end

  test "a viewer that joins later (console restart) still gets the window", %{
    identity: identity,
    request: request
  } do
    {:ok, handle, _} = Conversation.open(identity, request)
    send_events(handle.pid, frame("early"))
    wait_for_entries(handle, 3)

    task = Task.async(fn -> Conversation.catch_up(handle.conversation_id) end)
    assert {:ok, entries, _, _} = Task.await(task)
    assert Enum.any?(entries, &(&1.body["text"] == "early"))
    Conversation.close(handle, ok_result())
  end

  describe "stderr capture (feature 043)" do
    defp put_env!(key, value) do
      prev = Application.fetch_env(:autonomous, key)
      Application.put_env(:autonomous, key, value)

      on_exit(fn ->
        case prev do
          {:ok, v} -> Application.put_env(:autonomous, key, v)
          :error -> Application.delete_env(:autonomous, key)
        end
      end)
    end

    test "stderr lines interleave with events in mailbox order",
         %{identity: identity, request: request, root: root} do
      {:ok, handle, _} = Conversation.open(identity, request)
      send_events(handle.pid, ConversationEvents.stderr("warn one"))
      send_events(handle.pid, ConversationEvents.text("hello"))
      send_events(handle.pid, ConversationEvents.stderr("warn two"))
      ref = Conversation.close(handle, ok_result())

      entries = saved(root, ref)

      assert Enum.map(entries, & &1.kind) ==
               [:start, :stderr, :text, :stderr, :end]

      assert Enum.map(Enum.filter(entries, &(&1.kind == :stderr)), & &1.body["line"]) ==
               ["warn one", "warn two"]
    end

    test "credentials are masked in stderr lines and in a failed tool result",
         %{identity: identity, request: request, root: root} do
      System.put_env("GH_TOKEN", "ghp_supersecret1234")
      on_exit(fn -> System.delete_env("GH_TOKEN") end)

      {:ok, handle, _} = Conversation.open(identity, request)

      send_events(handle.pid, [
        ConversationEvents.stderr("auth failed ghp_supersecret1234"),
        ConversationEvents.tool_result("t", "exit with ghp_supersecret1234", true)
      ])

      ref = Conversation.close(handle, ok_result())
      contents = File.read!(ConversationFile.resolve(root, ref.path))
      refute contents =~ "supersecret"
      assert contents =~ "[masked:GH_TOKEN]"
    end

    test "a burst past head + tail records head, one notice, tail, then :end",
         %{identity: identity, request: request, root: root} do
      put_env!(:conversation_stderr_head, 2)
      put_env!(:conversation_stderr_tail, 3)

      {:ok, handle, _} = Conversation.open(identity, request)
      send_events(handle.pid, for(i <- 1..10, do: ConversationEvents.stderr("l#{i}")))
      ref = Conversation.close(handle, ok_result())

      entries = saved(root, ref)
      stderr = Enum.filter(entries, &(&1.kind == :stderr))

      assert Enum.map(stderr, & &1.body) == [
               %{"line" => "l1"},
               %{"line" => "l2"},
               %{"notice" => "dropped", "dropped" => 5},
               %{"line" => "l8"},
               %{"line" => "l9"},
               %{"line" => "l10"}
             ]

      assert List.last(entries).kind == :end
      assert ref.status == :captured
    end

    test "at or under the cap there is no notice",
         %{identity: identity, request: request, root: root} do
      put_env!(:conversation_stderr_head, 2)
      put_env!(:conversation_stderr_tail, 3)

      {:ok, handle, _} = Conversation.open(identity, request)
      send_events(handle.pid, for(i <- 1..5, do: ConversationEvents.stderr("l#{i}")))
      ref = Conversation.close(handle, ok_result())

      stderr = root |> saved(ref) |> Enum.filter(&(&1.kind == :stderr))
      assert length(stderr) == 5
      refute Enum.any?(stderr, &Map.has_key?(&1.body, "notice"))
    end

    test "a startup failure with stderr only (no other events) is recorded",
         %{identity: identity, request: request, root: root} do
      {:ok, handle, _} = Conversation.open(identity, request)
      send_events(handle.pid, ConversationEvents.stderr("Error: cannot read ~/.claude.json"))
      ref = Conversation.close(handle, ok_result())

      assert Enum.map(saved(root, ref), & &1.kind) == [:start, :stderr, :end]
    end

    test "a stderr message sent after close is a harmless no-op",
         %{identity: identity, request: request} do
      {:ok, handle, _} = Conversation.open(identity, request)
      Conversation.close(handle, ok_result())
      late = {:event, ConversationEvents.stderr("late")}
      assert send(handle.pid, late) == late
    end

    test "a fault while processing an event degrades capture, never crashes",
         %{identity: identity, request: request} do
      {:ok, handle, _} = Conversation.open(identity, request)
      send(handle.pid, {:event, :not_an_event})
      _ = :sys.get_state(handle.pid)
      assert Process.alive?(handle.pid)
      ref = Conversation.close(handle, ok_result())
      assert ref.status == :partial
    end

    test "SC-006: a 100,000-line flood keeps 2,000 lines + one notice, text and end intact",
         %{identity: identity, request: request, root: root} do
      {:ok, handle, _} = Conversation.open(identity, request)
      pid = handle.pid

      sender =
        Task.async(fn ->
          for i <- 1..100_000 do
            if rem(i, 25_000) == 0,
              do: for(e <- frame("f#{i}"), do: send(pid, {:event, e}))

            send(pid, {:event, ConversationEvents.stderr("line #{i}")})
          end

          :sent
        end)

      assert Task.await(sender, 30_000) == :sent
      {us, ref} = :timer.tc(fn -> Conversation.close(handle, ok_result()) end)
      assert us < 30_000_000
      assert ref.status == :captured

      entries = saved(root, ref)
      stderr = Enum.filter(entries, &(&1.kind == :stderr))
      lines = for %{body: %{"line" => l}} <- stderr, do: l
      assert length(lines) == 2000
      assert hd(lines) == "line 1"
      assert Enum.at(lines, 999) == "line 1000"
      assert Enum.at(lines, 1000) == "line 99001"
      assert List.last(lines) == "line 100000"

      assert [%{body: %{"dropped" => 98_000}}] =
               Enum.filter(stderr, &Map.has_key?(&1.body, "notice"))

      assert List.last(entries).kind == :end
      assert Enum.count(entries, &(&1.kind == :text)) == 4
    end
  end

  test "close/2 returns the ConversationRef shape after usage, stderr and a failed result",
       %{identity: identity, request: request} do
    {:ok, handle, _} = Conversation.open(identity, request)

    send_events(handle.pid, [
      ConversationEvents.usage(%{"output_tokens" => 5}),
      ConversationEvents.stderr("x")
    ])

    ref = Conversation.close(handle, %PhaseResult{status: :error, error: "CLI exited 1"})

    assert Map.keys(ref) |> Enum.sort() ==
             Map.keys(%ConversationRef{}) |> Enum.sort()

    assert ref.status in [:captured, :partial, :not_captured]
    assert ref.outcome == {:error, "CLI exited 1"}
  end

  describe "tool input and running calls (feature 071)" do
    defp end_body(root, ref), do: root |> saved(ref) |> List.last() |> Map.fetch!(:body)

    defp deadline_result,
      do: PhaseResult.deadline_exceeded(%PhaseResult{status: :error}, 1_000)

    test "a completed call has a tool_input entry between its call and its result",
         %{identity: identity, request: request, root: root} do
      {:ok, handle, _} = Conversation.open(identity, request)

      send_events(handle.pid, [
        ConversationEvents.tool_call("t1", "Bash", %{}),
        ConversationEvents.tool_input("t1", %{"command" => "npx playwright test"}),
        ConversationEvents.tool_result("t1", "ok")
      ])

      ref = Conversation.close(handle, ok_result())
      entries = saved(root, ref)

      assert Enum.map(entries, & &1.kind) == [:start, :tool_call, :tool_input, :tool_result, :end]

      assert %{"call_id" => "t1", "input" => %{"command" => "npx playwright test"}} =
               Enum.at(entries, 2).body

      refute Map.has_key?(end_body(root, ref), "running")
    end

    test "a call still running at the end is in end.running with its input and started_at",
         %{identity: identity, request: request, root: root} do
      {:ok, handle, _} = Conversation.open(identity, request)

      send_events(handle.pid, [
        ConversationEvents.tool_call("t1", "Bash", %{}),
        ConversationEvents.tool_input("t1", %{"command" => "npx playwright test"})
      ])

      ref = Conversation.close(handle, deadline_result())
      entries = saved(root, ref)
      call = Enum.find(entries, &(&1.kind == :tool_call))

      assert %{"status" => "deadline", "running" => [running]} = end_body(root, ref)

      assert running == %{
               "call_id" => "t1",
               "name" => "Bash",
               "input" => %{"command" => "npx playwright test"},
               "started_at" => call.at
             }
    end

    test "end.running is ordered by started_at ascending and only lists open calls",
         %{identity: identity, request: request, root: root} do
      {:ok, handle, _} = Conversation.open(identity, request)

      send_events(handle.pid, ConversationEvents.tool_call("a", "Bash", %{"command" => "one"}))
      Process.sleep(5)
      send_events(handle.pid, ConversationEvents.tool_call("b", "Bash", %{"command" => "two"}))
      Process.sleep(5)
      send_events(handle.pid, ConversationEvents.tool_call("c", "Bash", %{"command" => "three"}))
      send_events(handle.pid, ConversationEvents.tool_result("b", "done"))

      ref = Conversation.close(handle, deadline_result())
      %{"running" => running} = end_body(root, ref)

      assert Enum.map(running, & &1["call_id"]) == ["a", "c"]
      starts = Enum.map(running, & &1["started_at"])
      assert starts == Enum.sort(starts)
    end

    test "the same holds for a drain and for a session death",
         %{identity: identity, request: request, root: root} do
      for {result, opts} <- [
            {ok_result(), [drain_requested: true]},
            {%PhaseResult{status: :error, error: {:session_died, :ended_early, "x"}}, []}
          ] do
        identity = %{identity | ordinal: System.unique_integer([:positive])}
        {:ok, handle, _} = Conversation.open(identity, request)
        send_events(handle.pid, ConversationEvents.tool_call("t1", "Bash", %{"command" => "ls"}))
        ref = Conversation.close(handle, result, opts)

        assert %{"running" => [%{"call_id" => "t1", "input" => %{"command" => "ls"}}]} =
                 end_body(root, ref)
      end
    end

    test "a registry token in a command is masked in tool_input and end.running",
         %{identity: identity, request: request, root: root} do
      System.put_env("GH_TOKEN", "ghp_supersecret1234")
      on_exit(fn -> System.delete_env("GH_TOKEN") end)

      {:ok, handle, _} = Conversation.open(identity, request)

      send_events(handle.pid, [
        ConversationEvents.tool_call("t1", "Bash", %{}),
        ConversationEvents.tool_input("t1", %{"command" => "curl -H ghp_supersecret1234 x"})
      ])

      ref = Conversation.close(handle, deadline_result())
      contents = File.read!(ConversationFile.resolve(root, ref.path))

      refute contents =~ "supersecret"
      assert [%{"input" => %{"command" => cmd}}] = end_body(root, ref)["running"]
      assert cmd =~ "[masked:GH_TOKEN]"

      assert Enum.find(saved(root, ref), &(&1.kind == :tool_input)).body["input"]["command"] =~
               "[masked:GH_TOKEN]"
    end

    test "recording does not change the outcome or the capture status",
         %{identity: identity, request: request} do
      {:ok, handle, _} = Conversation.open(identity, request)

      send_events(handle.pid, [
        ConversationEvents.tool_call("t1", "Bash", %{}),
        ConversationEvents.tool_input("t1", %{"command" => "ls"}),
        # an input for a call the recorder never saw is dropped, never a crash
        ConversationEvents.tool_input("ghost", %{"command" => "x"})
      ])

      assert %ConversationRef{status: :captured, outcome: :deadline_exceeded} =
               Conversation.close(handle, deadline_result())
    end

    test "FakeAcp: a late-input call completes and one is still running at the deadline",
         %{identity: identity, root: root, tmp_dir: dir} do
      on_exit(&FakeAcp.reset/0)

      FakeAcp.configure(%{
        sessions: [
          %{
            stop_reason: "end_turn",
            steps: [
              %{
                tool_call: %{
                  id: "c1",
                  name: "Bash",
                  kind: "execute",
                  input: %{command: "echo done"}
                }
              },
              %{tool_result: %{id: "c1", status: "completed", output: "done"}},
              %{
                tool_call: %{
                  id: "c2",
                  name: "Bash",
                  kind: "execute",
                  input: %{command: "sleep 60"}
                }
              },
              %{sleep_ms: 30_000}
            ]
          }
        ]
      })

      session =
        Autonomous.SessionRequest.new!(
          prompt: "go",
          cwd: dir,
          model: "sonnet",
          env: %{},
          deadline_ms: 2_000,
          phase: :plan
        )

      {:ok, handle, _} = Conversation.open(identity, session)
      result = Autonomous.PhaseSession.run(session, 2_000, recorder: handle.pid)
      assert PhaseResult.deadline_exceeded?(result)
      ref = Conversation.close(handle, result)

      entries = saved(root, ref)

      inputs =
        for %{kind: :tool_input, body: b} <- entries, do: {b["call_id"], b["input"]["command"]}

      assert {"c1", "echo done"} in inputs
      assert {"c2", "sleep 60"} in inputs

      assert %{"status" => "deadline", "running" => [%{"call_id" => "c2", "name" => "Bash"} = r]} =
               end_body(root, ref)

      assert r["input"] == %{"command" => "sleep 60"}
      assert is_binary(r["started_at"])
    end
  end
end
