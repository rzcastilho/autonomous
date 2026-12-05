defmodule Autonomous.IssueReaderTest do
  use ExUnit.Case, async: true

  alias Autonomous.{Issue, IssueReader}

  @target %{host: "github.com", owner: "acme", repo: "ledger"}

  defp fixture(name), do: File.read!("test/fixtures/issue/#{name}.json")

  defp opts(cmd, extra \\ []) do
    [cmd: cmd, publish_env: %{"GH_TOKEN" => "ghp_secret_token_value"}, repo: "/tmp/target"] ++
      extra
  end

  test "argv is exactly the contract" do
    me = self()

    cmd = fn exe, args, o ->
      send(me, {:cmd, exe, args, o})
      {fixture("open"), 0}
    end

    assert {:ok, %Issue{number: 42}, "main"} = IssueReader.read(@target, 42, opts(cmd))
    assert_received {:cmd, "gh", args, o}

    assert args == [
             "api",
             "graphql",
             "--hostname",
             "github.com",
             "-F",
             "owner=acme",
             "-F",
             "name=ledger",
             "-F",
             "number=42",
             "-f",
             "query=" <> IssueReader.query()
           ]

    assert o[:cd] == "/tmp/target"
    assert o[:stderr_to_stdout] == true
    assert o[:env] == Autonomous.PullRequest.gh_env(%{"GH_TOKEN" => "ghp_secret_token_value"})
  end

  test "query selects no comments and no mutation" do
    q = IssueReader.query()
    refute q =~ ~r/comments|mutation|timeline|reactions|assignees/i
    assert q =~ "issueOrPullRequest(number: $number)"
  end

  test "classification is delegated" do
    for {fix, want} <- [
          {"closed", {:error, {:closed, 42}}},
          {"pull_request", {:error, {:pull_request, 42}}},
          {"not_found", {:error, {:not_found, 42}}}
        ] do
      assert IssueReader.read(@target, 42, opts(fn _, _, _ -> {fixture(fix), 0} end)) == want
    end
  end

  test "timeout" do
    cmd = fn _, _, _ ->
      Process.sleep(5_000)
      {"", 0}
    end

    assert IssueReader.read(@target, 42, opts(cmd, timeout_ms: 30)) ==
             {:error, {:unreadable, :timeout}}
  end

  test "non-zero exit gives a masked 500-byte excerpt" do
    long = "boom ghp_secret_token_value " <> String.duplicate("x", 900)
    cmd = fn _, _, _ -> {long, 1} end

    assert {:error, {:unreadable, {:gh_failed, 1, excerpt}}} =
             IssueReader.read(@target, 42, opts(cmd))

    assert byte_size(excerpt) <= 500 + 32
    refute excerpt =~ "ghp_secret_token_value"
    assert excerpt =~ "[masked:"
  end

  test "non-zero exit with a JSON body (gh exits 1 on `errors`) is still classified" do
    out = fixture("not_found") <> "gh: Could not resolve to an issue or pull request"
    cmd = fn _, _, _ -> {out, 1} end
    assert IssueReader.read(@target, 42, opts(cmd)) == {:error, {:not_found, 42}}
  end

  test "stderr notice after the JSON on exit 0 does not break decoding" do
    cmd = fn _, _, _ -> {fixture("open") <> "\ngh: a new release is available", 0} end
    assert {:ok, %Issue{number: 42}, "main"} = IssueReader.read(@target, 42, opts(cmd))
  end

  test "a token straddling the 500-byte cut is masked before truncation" do
    long = String.duplicate("x", 480) <> " ghp_secret_token_value tail"
    cmd = fn _, _, _ -> {long, 1} end

    assert {:error, {:unreadable, {:gh_failed, 1, excerpt}}} =
             IssueReader.read(@target, 42, opts(cmd))

    refute excerpt =~ "ghp_"
  end

  test "timeout kills the OS process the default runner started" do
    sh = System.find_executable("sh")
    pidfile = Path.join(System.tmp_dir!(), "gh_pid_#{System.unique_integer([:positive])}")

    cmd = fn _exe, _args, o ->
      # Stand-in for `gh`: records its pid, then hangs.
      port =
        Port.open({:spawn_executable, sh}, [
          :binary,
          :exit_status,
          args: ["-c", "echo $$ > #{pidfile}; exec sleep 30"]
        ])

      {:os_pid, pid} = Port.info(port, :os_pid)
      send(o[:os_pid_to], {:gh_os_pid, pid})
      receive do: ({^port, {:exit_status, c}} -> {"", c})
    end

    assert IssueReader.read(@target, 42, opts(cmd, timeout_ms: 300)) ==
             {:error, {:unreadable, :timeout}}

    Process.sleep(300)
    pid = pidfile |> File.read!() |> String.trim()
    {_, status} = System.cmd("kill", ["-0", pid], stderr_to_stdout: true)
    assert status != 0, "child process still alive"
    File.rm(pidfile)
  end

  test "bad JSON" do
    assert IssueReader.read(@target, 42, opts(fn _, _, _ -> {"not json", 0} end)) ==
             {:error, {:unreadable, :bad_response}}
  end

  describe "pr_state/2" do
    test "maps OPEN CLOSED MERGED" do
      for {raw, atom} <- [{"OPEN", :open}, {"CLOSED", :closed}, {"MERGED", :merged}] do
        me = self()

        cmd = fn "gh", args, _ ->
          send(me, {:args, args})
          {~s({"state":"#{raw}"}), 0}
        end

        assert IssueReader.pr_state("https://github.com/acme/ledger/pull/9", opts(cmd)) ==
                 {:ok, atom}

        assert_received {:args,
                         [
                           "pr",
                           "view",
                           "https://github.com/acme/ledger/pull/9",
                           "--json",
                           "state"
                         ]}
      end
    end

    test "unexpected state and failures" do
      assert IssueReader.pr_state("u", opts(fn _, _, _ -> {~s({"state":"DRAFT"}), 0} end)) ==
               {:error, {:unexpected_state, "DRAFT"}}

      assert {:error, {:gh_failed, 1, "nope"}} =
               IssueReader.pr_state("u", opts(fn _, _, _ -> {"nope", 1} end))

      assert {:error, :timeout} =
               IssueReader.pr_state(
                 "u",
                 opts(fn _, _, _ -> Process.sleep(5_000) end, timeout_ms: 30)
               )
    end
  end
end
