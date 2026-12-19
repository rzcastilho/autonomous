defmodule Autonomous.Init.SessionTest do
  use ExUnit.Case, async: false

  alias Autonomous.FakeAcp
  alias Autonomous.Init.Session

  @moduletag :tmp_dir
  @moduletag :capture_log

  setup %{tmp_dir: root} do
    FakeAcp.use(:default)
    on_exit(&FakeAcp.reset/0)

    worktree = Path.join(root, "wt")
    state_dir = Path.join(root, "init/t-1a2b/20261125T120000Z")
    File.mkdir_p!(worktree)
    File.mkdir_p!(state_dir)

    prepare = %{"worktree" => worktree, "segment" => "t-1a2b", "fork" => "abc"}
    %{prepare: prepare, state_dir: state_dir, root: root}
  end

  # One session that says `text` (when non-empty) and reports `cost` USD (when given).
  defp session(text, cost \\ nil) do
    steps =
      if(text == "", do: [], else: [%{text: text}]) ++
        if(cost, do: [%{usage: %{cost: cost}}], else: [])

    %{sessions: [%{steps: steps}]}
  end

  defp run(ctx, attempt \\ 1) do
    Session.run(ctx.prepare, attempt,
      state_dir: ctx.state_dir,
      autonomous_root: Path.join(ctx.root, "auto")
    )
  end

  test "records an :init conversation and writes the session record", ctx do
    assert {:ok, record} = run(ctx)

    assert record["version"] == 1
    assert record["attempt"] == 1
    assert record["status"] == "ok"
    assert record["reason"] == nil
    assert record["model"] == "opus"
    assert record["capture"] == ["captured"]
    assert [conversation] = record["conversations"]

    # the file lives under <autonomous_root>/transcripts/<segment>/init/conversations/init/<stamp>/
    assert conversation =~
             Path.join(
               ctx.root,
               "auto/transcripts/t-1a2b/init/conversations/init/20261125T120000Z/"
             )

    assert File.regular?(conversation)

    on_disk =
      ctx.state_dir |> Path.join("attempt-1.session.json") |> File.read!() |> Jason.decode!()

    assert on_disk == record
  end

  describe "harness and model (066)" do
    test "without options: the built-in harness and its init model; the headless rule in its words",
         ctx do
      assert {:ok, record} = run(ctx)
      assert record["harness"] == "claude"
      assert record["model"] == "opus"
      assert FakeAcp.last_prompt() =~ "the Bash call, keep it below the time left"
    end

    test "--harness/--model: the session runs there, with that harness's words and the model asked",
         ctx do
      FakeAcp.use(:default)

      assert {:ok, record} =
               Session.run(ctx.prepare, 1,
                 state_dir: ctx.state_dir,
                 autonomous_root: Path.join(ctx.root, "auto"),
                 harness: "stub",
                 model: "fast"
               )

      assert record["harness"] == "stub"
      assert record["model"] == "fast"
      assert FakeAcp.last_prompt() =~ "the shell call, keep it below the time left"
      assert [%{"model" => "fast"}] = FakeAcp.received()
    end

    test "--harness alone takes that harness's own init default", ctx do
      assert {:ok, record} =
               Session.run(ctx.prepare, 1,
                 state_dir: ctx.state_dir,
                 autonomous_root: Path.join(ctx.root, "auto"),
                 harness: "stub"
               )

      assert record["model"] == "deep"
    end
  end

  describe "closing (feature 062)" do
    @closing_secret "sk-test-closing-0123456789"

    test "stores the final text and keeps version 1", ctx do
      FakeAcp.configure(session("done", 0.1))
      assert {:ok, record} = run(ctx)
      assert record["version"] == 1
      assert record["closing"] == "done"
    end

    test "stores it masked: a seeded credential value is absent", ctx do
      prev = System.get_env("ANTHROPIC_API_KEY")
      System.put_env("ANTHROPIC_API_KEY", @closing_secret)

      on_exit(fn ->
        if prev,
          do: System.put_env("ANTHROPIC_API_KEY", prev),
          else: System.delete_env("ANTHROPIC_API_KEY")
      end)

      FakeAcp.configure(session("## image.apt\nkey #{@closing_secret}", 0.1))
      assert {:ok, record} = run(ctx)

      # Masked twice over: the v3 harness redacts known secret values in the agent's output
      # ("[REDACTED]") before it reaches us, and `CredentialMask` covers what it does not.
      assert record["closing"] =~ ~r/\[(REDACTED|masked:ANTHROPIC_API_KEY)\]/
      refute record["closing"] =~ @closing_secret
      refute File.read!(Path.join(ctx.state_dir, "attempt-1.session.json")) =~ @closing_secret
    end

    test "is null when the session produced no text", ctx do
      FakeAcp.configure(session("", 0.1))
      assert {:ok, record} = run(ctx)
      assert record["closing"] == nil
    end
  end

  test "reported spend is the cost, source actual", ctx do
    FakeAcp.configure(session("done", 0.25))

    assert {:ok, record} = run(ctx)
    assert record["cost_usd"] == 0.25
    assert record["cost_source"] == "actual"
  end

  test "tokens with a priced model are costed from tokens, source tokens (065)", ctx do
    prior_env = System.get_env("ANTHROPIC_DEFAULT_OPUS_MODEL")
    prior_prices = Application.fetch_env(:autonomous, :model_prices)
    System.put_env("ANTHROPIC_DEFAULT_OPUS_MODEL", "claude-opus-5-5")

    Application.put_env(:autonomous, :model_prices, %{
      "claude-opus-5-5" => %{input: 4.0, output: 20.0, cache_read: 0.2, cache_write: 5.0}
    })

    on_exit(fn ->
      if prior_env,
        do: System.put_env("ANTHROPIC_DEFAULT_OPUS_MODEL", prior_env),
        else: System.delete_env("ANTHROPIC_DEFAULT_OPUS_MODEL")

      case prior_prices do
        {:ok, v} -> Application.put_env(:autonomous, :model_prices, v)
        :error -> Application.delete_env(:autonomous, :model_prices)
      end
    end)

    FakeAcp.configure(FakeAcp.scenario(:priced_tokens))

    assert {:ok, record} = run(ctx)
    assert record["cost_source"] == "tokens"

    assert_in_delta record["cost_usd"],
                    (1000 * 4 + 500 * 20 + 2000 * 0.2 + 300 * 5) / 1.0e6,
                    1.0e-9
  end

  test "no reported spend falls back to the :init estimate", ctx do
    FakeAcp.configure(session("done"))

    assert {:ok, record} = run(ctx)
    assert record["cost_usd"] == 0.60
    assert record["cost_source"] == "estimate"
  end

  test "a session that did not finish is recorded failed", ctx do
    # The agent exits after its first step, every time: a session that did not finish.
    FakeAcp.configure(%{sessions: [%{steps: [%{text: "a"}, %{text: "b"}], exit_after_steps: 1}]})

    assert {:failed, record} = run(ctx)
    assert record["status"] == "failed"
    assert is_binary(record["reason"])
  end

  describe "attempt 2 (US4)" do
    test "runs a fresh session with the feedback and writes attempt-2.session.json", ctx do
      assert {:ok, _} = run(ctx, 1)

      assert {:ok, record} =
               Session.run(ctx.prepare, 2,
                 state_dir: ctx.state_dir,
                 autonomous_root: Path.join(ctx.root, "auto"),
                 fork: ctx.prepare["fork"],
                 feedback: "check 2 (file validates) failed:\nunknown key\n"
               )

      assert record["attempt"] == 2
      assert record["status"] == "ok"
      assert File.regular?(Path.join(ctx.state_dir, "attempt-2.session.json"))
      assert File.regular?(Path.join(ctx.state_dir, "attempt-1.session.json"))

      # the prompt the agent saw embeds the fork and the feedback
      prompt = FakeAcp.last_prompt()
      assert prompt =~ "unknown key"
      assert prompt =~ "abc"
      refute prompt =~ "{{"
    end

    test "a session that died is restarted once and records two conversations", ctx do
      FakeAcp.configure(%{sessions: [%{exit_before_init: true}, %{steps: [%{text: "done"}]}]})

      assert {:ok, record} = run(ctx)
      assert record["status"] == "ok"
      assert [first, second] = record["conversations"]
      assert first != second
      assert length(record["capture"]) == 2
    end

    test "a second death is not restarted again", ctx do
      FakeAcp.configure(%{sessions: [%{exit_before_init: true}]})

      assert {:failed, record} = run(ctx)
      assert record["status"] == "failed"
      assert length(record["conversations"]) == 2
      assert record["reason"] =~ "session"
    end
  end

  describe "readable and run-free (US6, FR-016, SC-007)" do
    @secret "sk-test-secret-0123456789"

    setup do
      prev = System.get_env("ANTHROPIC_API_KEY")
      System.put_env("ANTHROPIC_API_KEY", @secret)

      on_exit(fn ->
        if prev,
          do: System.put_env("ANTHROPIC_API_KEY", prev),
          else: System.delete_env("ANTHROPIC_API_KEY")
      end)
    end

    defp table_sizes do
      for t <- :mnesia.system_info(:tables), t != :schema, into: %{} do
        {t, :mnesia.table_info(t, :size)}
      end
    end

    @tag skip:
           "065 T043: the recorder consumes normalized events (format 3); until then no text entry is recorded"
    test "the conversation file is owner-only, under the transcript root, and masked", ctx do
      FakeAcp.configure(session("key is #{@secret}"))

      assert {:ok, %{"conversations" => [file]}} = run(ctx)

      assert file =~ Path.join(ctx.root, "auto/transcripts/t-1a2b/init/")
      assert Bitwise.band(File.stat!(file).mode, 0o777) == 0o600

      body = File.read!(file)
      refute body =~ @secret
      assert body =~ "[masked:ANTHROPIC_API_KEY]"
    end

    test "no run record, feature or store write exists after the session", ctx do
      before = table_sizes()
      assert {:ok, _} = run(ctx)
      assert table_sizes() == before
    end

    test "Init.Runtime starts no store, worker, coordinator or endpoint child" do
      {:ok, {_flags, specs}} = Autonomous.Init.Runtime.init([])
      ids = Enum.map(specs, & &1.id)

      refute Enum.any?(ids, fn id ->
               inspect(id) =~ ~r/Store|Workers|Coordinator|Endpoint|Ledger|RunnerSup/
             end)

      assert Autonomous.SessionSup in ids
    end
  end
end
