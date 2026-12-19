defmodule Autonomous.Web.TranscriptsLiveTest do
  # Mutates :repo app env and touches the store — must not run concurrently
  # with another test claiming those globals. StoreCase (018) clears every
  # store table before each test.
  use Autonomous.StoreCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Autonomous.{Conversation, ConversationIdentity, Layout, PhaseResult, RepoIdentity}
  alias Jido.Harness.RunRequest

  @endpoint Autonomous.Web.Endpoint

  setup do
    prior_repo = Application.get_env(:autonomous, :repo)
    repo = Path.join(System.tmp_dir!(), "tr_live_repo_#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    {_, 0} = System.cmd("git", ["init", "-q", repo])

    {_, 0} =
      System.cmd("git", [
        "-C",
        repo,
        "remote",
        "add",
        "origin",
        "git@example.com:test/#{Path.basename(repo)}.git"
      ])

    Application.put_env(:autonomous, :repo, repo)

    on_exit(fn ->
      File.rm_rf(repo)

      case prior_repo do
        nil -> Application.delete_env(:autonomous, :repo)
        v -> Application.put_env(:autonomous, :repo, v)
      end
    end)

    {:ok, conn: Phoenix.ConnTest.build_conn(), repo: repo}
  end

  defp minimal_attempt(feature_id, phase, ordinal \\ 1) do
    now = DateTime.utc_now()

    %{
      feature_id: feature_id,
      phase: phase,
      ordinal: ordinal,
      step: ordinal,
      label: Atom.to_string(phase),
      started_at: now,
      ended_at: now,
      duration_ms: 0,
      outcome: :ok,
      model: "sonnet",
      cost_usd: 0.0,
      cost_kind: :estimate,
      session_id: "s1",
      error: nil
    }
  end

  # `entries`: `[{feature_id, phase, transcript_body_or_nil}]` — opens one
  # store run and records one phase attempt per entry, so the picker sees a
  # coherent run to browse (018).
  defp seed_run(repo, entries) do
    repo_id = RepoIdentity.partition(repo)
    {:ok, segment} = RepoIdentity.resolve(repo)
    {:ok, layout} = Layout.build(repo, segment, :ad_hoc)

    feature_ids = entries |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features:
          feature_ids
          |> Enum.with_index(1)
          |> Enum.map(fn {id, idx} ->
            %{
              feature_id: id,
              slug: "slug-#{id}",
              path: "#{id}.md",
              number: idx,
              group: :backlog,
              created_at: nil
            }
          end),
        settings: %{},
        scope: :ad_hoc,
        layout: layout
      })

    Enum.each(entries, fn entry ->
      {feature_id, phase, body, extra} =
        case entry do
          {f, p, b} -> {f, p, b, %{}}
          {f, p, b, x} -> {f, p, b, x}
        end

      :ok =
        Writer.record_phase_attempt({repo_id, run_id}, %{
          attempt: Map.merge(minimal_attempt(feature_id, phase), extra),
          transcript: body
        })
    end)

    run_id
  end

  test "selecting a feature+phase with an existing transcript renders its body", %{
    conn: conn,
    repo: repo
  } do
    run_id = seed_run(repo, [{"t1", :plan, "# plan\n\nsome durable transcript body"}])

    {:ok, view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=t1&phase=plan")

    assert html =~ "some durable transcript body"
    assert html =~ ~s(data-state="found")

    html = render_click(view, "select_attempt", %{"index" => "0"})
    assert html =~ "some durable transcript body"
  end

  test "selecting an attempt with no recorded transcript body shows an explicit not-found state",
       %{conn: conn, repo: repo} do
    run_id = seed_run(repo, [{"t2", :specify, nil}])

    {:ok, _view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=t2&phase=specify")

    assert html =~ ~s(data-state="not-yet-written")
    assert html =~ "No transcript recorded for this attempt"
    refute html =~ "some durable transcript body"
  end

  test "switching feature via the sidebar defaults to that feature's latest attempt", %{
    conn: conn,
    repo: repo
  } do
    run_id =
      seed_run(repo, [
        {"t3", :specify, "# specify\n\nt3 body"},
        {"t4", :plan, "# plan\n\nt4 body"}
      ])

    {:ok, view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=t3")
    assert html =~ "t3 body"

    html = render_click(view, "select_feature", %{"id" => "t4"})
    assert html =~ "t4 body"
    refute html =~ "t3 body"
  end

  test "renders the no-transcripts empty state when nothing has been written yet", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/transcripts")

    assert html =~ ~s(data-state="no-transcripts")
  end

  test "with no run_id and nothing in flight, falls back to the repo's most recent completed run",
       %{conn: conn, repo: repo} do
    repo_id = RepoIdentity.partition(repo)
    run_id = seed_run(repo, [{"t5", :specify, "# specify\n\nt5 body"}])
    :ok = Writer.close_run({repo_id, run_id}, :all_done, [])

    {:ok, _view, html} = live(conn, "/transcripts")

    assert html =~ "t5 body"
    assert html =~ "run #{run_id}"
  end

  test "an explicit ?attempt= index selects that attempt directly", %{conn: conn, repo: repo} do
    repo_id = RepoIdentity.partition(repo)
    {:ok, segment} = RepoIdentity.resolve(repo)
    {:ok, layout} = Layout.build(repo, segment, :ad_hoc)

    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features: [
          %{
            feature_id: "t6",
            slug: "slug-t6",
            path: "t6.md",
            number: 6,
            group: :backlog,
            created_at: nil
          }
        ],
        settings: %{},
        scope: :ad_hoc,
        layout: layout
      })

    :ok =
      Writer.record_phase_attempt({repo_id, run_id}, %{
        attempt: minimal_attempt("t6", :specify, 1),
        transcript: "first attempt body"
      })

    :ok =
      Writer.record_phase_attempt({repo_id, run_id}, %{
        attempt: minimal_attempt("t6", :specify, 2),
        transcript: "second attempt body"
      })

    {:ok, _view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=t6&attempt=0")

    assert html =~ "first attempt body"
    refute html =~ "second attempt body"
  end

  test "an out-of-range ?attempt= index falls back to the latest attempt", %{
    conn: conn,
    repo: repo
  } do
    run_id = seed_run(repo, [{"t7", :specify, "# specify\n\nt7 body"}])

    {:ok, _view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=t7&attempt=99")

    assert html =~ "t7 body"
  end

  test "a garbage ?phase= value is ignored, falling back to the latest attempt", %{
    conn: conn,
    repo: repo
  } do
    run_id = seed_run(repo, [{"t8", :specify, "# specify\n\nt8 body"}])

    {:ok, _view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=t8&phase=not-a-phase")

    assert html =~ "t8 body"
  end

  test "a feature with no recorded attempts shows the no-attempts state, not a crash", %{
    conn: conn,
    repo: repo
  } do
    repo_id = RepoIdentity.partition(repo)
    {:ok, segment} = RepoIdentity.resolve(repo)
    {:ok, layout} = Layout.build(repo, segment, :ad_hoc)

    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features: [
          %{
            feature_id: "t9",
            slug: "slug-t9",
            path: "t9.md",
            number: 9,
            group: :backlog,
            created_at: nil
          }
        ],
        settings: %{},
        scope: :ad_hoc,
        layout: layout
      })

    {:ok, _view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=t9")

    assert html =~ "No attempts recorded yet for t9"
  end

  test "a repo with no in-flight or past run has nothing to browse" do
    bare = Path.join(System.tmp_dir!(), "tr_live_bare_#{System.unique_integer([:positive])}")
    File.mkdir_p!(bare)
    {_, 0} = System.cmd("git", ["init", "-q", bare])
    on_exit(fn -> File.rm_rf(bare) end)

    Application.put_env(:autonomous, :repo, bare)

    {:ok, _view, html} = live(Phoenix.ConnTest.build_conn(), "/transcripts")
    assert html =~ ~s(data-state="no-transcripts")
  end

  # ---- 033 US1

  test "the run selector lists recent runs and defaults to the latest (033)", %{
    conn: conn,
    repo: repo
  } do
    run_a = seed_run(repo, [{"s1", :specify, "# a\n\nbody a"}])
    run_b = seed_run(repo, [{"s2", :specify, "# b\n\nbody b"}])

    {:ok, _view, html} = live(conn, "/transcripts?run_id=#{run_a}")

    assert html =~ ~s(<select id="transcript-run" name="run_id" class="console-input")
    assert html =~ ~s(value="#{run_a}" selected)
    assert html =~ ~s(value="#{run_b}")
    assert html =~ "body a"
  end

  test "changing the run selector patches to ?run_id= and loads that run (033)", %{
    conn: conn,
    repo: repo
  } do
    run_a = seed_run(repo, [{"s1", :specify, "# a\n\nbody a"}])
    run_b = seed_run(repo, [{"s2", :specify, "# b\n\nbody b"}])

    {:ok, view, _html} = live(conn, "/transcripts?run_id=#{run_a}")
    render_change(view, "select_run", %{"run_id" => run_b})

    assert_patch(view, "/transcripts?run_id=#{run_b}")
    html = render(view)
    assert html =~ "body b"
    refute html =~ "body a"
  end

  test "transcript markup renders as formatted HTML and embedded tags stay inert (033)", %{
    conn: conn,
    repo: repo
  } do
    run_id =
      seed_run(repo, [
        {"m1", :plan,
         "# Plan\n\nsome **bold** and `code`\n\n- one\n- two\n\n<script>alert(1)</script>"}
      ])

    {:ok, _view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=m1&phase=plan")

    assert html =~ "<h1>Plan</h1>"
    assert html =~ "<strong>bold</strong>"
    assert html =~ "<code>code</code>"
    assert html =~ "<ul><li>one</li><li>two</li></ul>"
    assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
    refute html =~ "<script>alert(1)"
    refute html =~ "<pre class=\"transcript-body\">"
  end

  # ---- 040: saved conversation pane -----------------------------------------

  defp transcript_root(repo) do
    {:ok, segment} = RepoIdentity.resolve(repo)
    {:ok, layout} = Layout.build(repo, segment, :ad_hoc)
    layout.transcript_root
  end

  # Records a real conversation file under the run's transcript root and
  # returns its ref; `n` assistant entries, closed with `result`.
  defp record_conversation(repo, feature_id, n, result) do
    identity = %ConversationIdentity{
      repo_id: "o:repo",
      run_id: "r000001",
      feature_id: feature_id,
      phase: :plan,
      ordinal: 1,
      kind: :phase,
      transcript_root: transcript_root(repo)
    }

    {:ok, handle, _req} =
      Conversation.open(identity, RunRequest.new!(%{prompt: "do it", model: "opus"}))

    # each text is followed by a tool result: it flushes the text run and opens the
    # next turn, so `n` texts are `n` entries and `n` turns
    for i <- 1..n//1 do
      Autonomous.ConversationEvents.feed(handle.pid, [
        Autonomous.ConversationEvents.text("saved line #{i}"),
        Autonomous.ConversationEvents.tool_result("r#{i}", "ok")
      ])
    end

    Conversation.close(handle, result)
  end

  @ok %PhaseResult{status: :ok, session_id: "s1", final_text: "x"}

  test "a captured conversation renders from its saved file, 500 entries at a time (040)", %{
    conn: conn,
    repo: repo
  } do
    ref = record_conversation(repo, "c1", 260, @ok)
    assert ref.status == :captured

    run_id = seed_run(repo, [{"c1", :plan, "final text body", %{conversations: [ref]}}])
    {:ok, view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=c1&attempt=0")

    assert html =~ "saved line 1"
    refute html =~ "saved line 260"
    assert has_element?(view, "[data-load-next]", "load next 500")

    html = view |> element("[data-load-next]") |> render_click()
    assert html =~ "saved line 260"
    assert html =~ ~s(data-kind="end")
    refute has_element?(view, "[data-load-next]")
  end

  test "a saved conversation shows a static status line, equal to the live end state (042)", %{
    conn: conn,
    repo: repo
  } do
    ref = record_conversation(repo, "c3", 3, @ok)
    run_id = seed_run(repo, [{"c3", :plan, "body", %{conversations: [ref]}}])

    {:ok, view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=c3&attempt=0")

    assert has_element?(view, ~s(section[data-conv-status][role="region"]))
    assert has_element?(view, "[data-activity]", "completed")
    assert has_element?(view, ~s([data-activity] [data-status="done"]))
    assert has_element?(view, "[data-elapsed]")

    # no live clock, no pulse
    refute has_element?(view, ~s([data-conv-status] .transcript-live[data-live="true"]))
    refute html =~ "phx-hook=\"Tick"

    # same fold over the same file as the live view would have produced
    {:ok, entries, :eof} =
      Autonomous.ConversationFile.page(Path.join(transcript_root(repo), ref.path), 0, 500)

    status = Autonomous.Web.SessionStatus.apply_all(Autonomous.Web.SessionStatus.new(), entries)
    assert has_element?(view, "[data-turns]", "turns #{status.turns}")
    assert has_element?(view, "[data-tools]", "tools #{status.tool_calls}")
    assert status.turns == 3
  end

  test "a failed outcome renders the same as live: error text, never a clean finish",
       %{conn: conn, repo: repo} do
    {:ok, handle, _req} =
      Conversation.open(
        %ConversationIdentity{
          repo_id: "o:repo",
          run_id: "r000001",
          feature_id: "c5",
          phase: :plan,
          ordinal: 1,
          kind: :phase,
          transcript_root: transcript_root(repo)
        },
        RunRequest.new!(%{prompt: "do it", model: "opus"})
      )

    ref = Conversation.close(handle, %PhaseResult{status: :error, error: "CLI exited 1"})

    run_id = seed_run(repo, [{"c5", :plan, "body", %{conversations: [ref]}}])
    {:ok, view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=c5&attempt=0")

    assert html =~ "CLI exited 1"
    refute has_element?(view, ~s([data-activity] [data-status="done"]))
    assert has_element?(view, ~s([data-activity] [data-status="failed"]))
  end

  test "stderr rows and the final token figure match the live end state (043)", %{
    conn: conn,
    repo: repo
  } do
    {:ok, handle, _req} =
      Conversation.open(
        %ConversationIdentity{
          repo_id: "o:repo",
          run_id: "r000001",
          feature_id: "c6",
          phase: :plan,
          ordinal: 1,
          kind: :phase,
          transcript_root: transcript_root(repo)
        },
        RunRequest.new!(%{prompt: "do it", model: "opus"})
      )

    alias Autonomous.ConversationEvents, as: Ev

    Ev.feed(handle.pid, [
      Ev.stderr("warn"),
      Ev.stderr("warn"),
      Ev.stderr("warn"),
      Ev.usage(%{"input_tokens" => 1200, "output_tokens" => 450})
    ])

    ref = Conversation.close(handle, @ok)
    run_id = seed_run(repo, [{"c6", :plan, "body", %{conversations: [ref]}}])
    {:ok, view, _html} = live(conn, "/transcripts?run_id=#{run_id}&feature=c6&attempt=0")

    assert has_element?(view, ".conv-stderr", "warn")
    assert has_element?(view, "[data-repeat]", "×3")
    assert has_element?(view, "[data-tokens]", "in 1.2k · out 450")

    {:ok, entries, :eof} =
      Autonomous.ConversationFile.page(Path.join(transcript_root(repo), ref.path), 0, 500)

    status = Autonomous.Web.SessionStatus.apply_all(Autonomous.Web.SessionStatus.new(), entries)
    assert Autonomous.Web.SessionStatus.tokens_text(status) == "in 1.2k · out 450"
  end

  test "load-next folds the next page into the static status line (042)", %{
    conn: conn,
    repo: repo
  } do
    ref = record_conversation(repo, "c4", 260, @ok)
    run_id = seed_run(repo, [{"c4", :plan, "body", %{conversations: [ref]}}])

    {:ok, view, _html} = live(conn, "/transcripts?run_id=#{run_id}&feature=c4&attempt=0")
    refute has_element?(view, "[data-activity]", "completed")
    assert has_element?(view, "[data-turns]", "turns 250")

    view |> element("[data-load-next]") |> render_click()
    assert has_element?(view, "[data-turns]", "turns 260")
    assert has_element?(view, "[data-activity]", "completed")
  end

  test "show all frames toggles, patches the URL, and leaves the status line unchanged (042)", %{
    conn: conn,
    repo: repo
  } do
    ref = record_conversation(repo, "c5", 3, @ok)
    run_id = seed_run(repo, [{"c5", :plan, "body", %{conversations: [ref]}}])

    {:ok, view, _html} = live(conn, "/transcripts?run_id=#{run_id}&feature=c5&attempt=0")
    assert has_element?(view, ~s(input[data-frames="default"]))
    turns = view |> element("[data-turns]") |> render()

    view |> element(".conv-frames input") |> render_click()

    assert_patch(
      view,
      "/transcripts?run_id=#{run_id}&feature=c5&attempt=0&session=0&frames=all"
    )

    assert has_element?(view, ~s(input[data-frames="all"]))
    assert view |> element("[data-turns]") |> render() == turns
    assert has_element?(view, ~s(.conv-row[data-kind="end"]))

    {:ok, view2, _} =
      live(conn, "/transcripts?run_id=#{run_id}&feature=c5&attempt=0&frames=all")

    assert has_element?(view2, ~s(input[data-frames="all"]))
  end

  test "the session param selects a ref; retried phases list both sessions (040)", %{
    conn: conn,
    repo: repo
  } do
    first =
      record_conversation(repo, "c2", 1, %PhaseResult{
        status: :error,
        subtype: "orchestrator_deadline"
      })

    second = record_conversation(repo, "c2", 2, @ok)
    run_id = seed_run(repo, [{"c2", :plan, "body", %{conversations: [first, second]}}])

    {:ok, view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=c2&attempt=0")
    assert html =~ "session 1"
    assert html =~ "session 2"
    assert html =~ "saved line 2"

    html = view |> element(~s([data-session-select="0"])) |> render_click()
    refute html =~ "saved line 2"
    assert html =~ "saved line 1"
    assert html =~ "deadline exceeded"

    {:ok, _view, html} =
      live(conn, "/transcripts?run_id=#{run_id}&feature=c2&attempt=0&session=0")

    refute html =~ "saved line 2"
  end

  test "a partial conversation shows its rows then says it ended without an end marker", %{
    conn: conn,
    repo: repo
  } do
    ref = record_conversation(repo, "c3", 1, @ok)
    partial = %{ref | status: :partial, reason: :recorder_down}
    run_id = seed_run(repo, [{"c3", :plan, "body", %{conversations: [partial]}}])

    {:ok, _view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=c3&attempt=0")
    assert html =~ "saved line 1"
    assert html =~ "ended without an end marker"
    assert html =~ "the recorder stopped before the session ended"
  end

  test "a not-captured ref shows the reason above the final text", %{conn: conn, repo: repo} do
    ref = %Autonomous.Store.Records.ConversationRef{
      conversation_id: "plan-1-x",
      status: :not_captured,
      reason: {:open_failed, :eacces}
    }

    run_id = seed_run(repo, [{"c4", :plan, "the final text", %{conversations: [ref]}}])
    {:ok, _view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=c4&attempt=0")
    assert html =~ "No full conversation captured: could not open the conversation file"
    assert html =~ "the final text"
  end

  test "a pre-040 attempt (conversations nil) shows the final text with a note", %{
    conn: conn,
    repo: repo
  } do
    run_id = seed_run(repo, [{"c5", :plan, "old final text", %{conversations: nil}}])
    {:ok, _view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=c5&attempt=0")

    assert html =~
             "No full conversation was recorded for this attempt (recorded before feature 040)."

    assert html =~ "old final text"
  end

  test "a recorded but missing file says where it should be and keeps the final text", %{
    conn: conn,
    repo: repo
  } do
    ref = record_conversation(repo, "c6", 1, @ok)
    File.rm!(Path.join(transcript_root(repo), ref.path))
    run_id = seed_run(repo, [{"c6", :plan, "fallback text", %{conversations: [ref]}}])

    {:ok, _view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=c6&attempt=0")
    assert html =~ "Saved conversation missing at #{ref.path}"
    assert html =~ "fallback text"
  end

  test "a deadline-cut file shows the unfinished call and the deadline end marker", %{
    conn: conn,
    repo: repo
  } do
    identity = %ConversationIdentity{
      repo_id: "o:repo",
      run_id: "r000001",
      feature_id: "c7",
      phase: :plan,
      ordinal: 1,
      kind: :phase,
      transcript_root: transcript_root(repo)
    }

    {:ok, handle, _} = Conversation.open(identity, RunRequest.new!(%{prompt: "p", model: "opus"}))

    Autonomous.ConversationEvents.feed(handle.pid, [
      Autonomous.ConversationEvents.tool_call("t1", "Bash", %{"command" => "sleep"})
    ])

    ref =
      Conversation.close(handle, %PhaseResult{status: :error, subtype: "orchestrator_deadline"})

    run_id = seed_run(repo, [{"c7", :plan, nil, %{conversations: [ref]}}])

    {:ok, view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=c7&attempt=0")
    assert has_element?(view, ~s([data-kind="tool_call"][data-unfinished="true"]))
    assert html =~ "deadline exceeded"
  end

  test "071: a deadline-cut file names the command still running, from the file alone", %{
    conn: conn,
    repo: repo
  } do
    identity = %ConversationIdentity{
      repo_id: "o:repo",
      run_id: "r000001",
      feature_id: "c9",
      phase: :plan,
      ordinal: 1,
      kind: :phase,
      transcript_root: transcript_root(repo)
    }

    {:ok, handle, _} = Conversation.open(identity, RunRequest.new!(%{prompt: "p", model: "opus"}))

    Autonomous.ConversationEvents.feed(handle.pid, [
      Autonomous.ConversationEvents.tool_call("t1", "Bash", %{}),
      Autonomous.ConversationEvents.tool_input("t1", %{"command" => "npx playwright test"})
    ])

    ref =
      Conversation.close(handle, %PhaseResult{status: :error, subtype: "orchestrator_deadline"})

    run_id = seed_run(repo, [{"c9", :plan, nil, %{conversations: [ref]}}])

    {:ok, view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=c9&attempt=0")

    assert has_element?(view, ~s([data-kind="tool_call"][data-unfinished="true"]))
    assert html =~ "deadline exceeded · last command still running for"
    assert html =~ "npx playwright test"
  end

  test "listings do no conversation file I/O (FR-021)", %{conn: conn, repo: repo} do
    ref = record_conversation(repo, "c8", 1, @ok)
    run_id = seed_run(repo, [{"c8", :plan, "b", %{conversations: [ref]}}])
    File.rm!(Path.join(transcript_root(repo), ref.path))

    # The picker and tabs render from refs alone; only the selected attempt's
    # pane touches the file (and reports it missing).
    {:ok, _view, html} = live(conn, "/transcripts?run_id=#{run_id}&feature=c8")
    assert html =~ "plan#01"
  end
end
