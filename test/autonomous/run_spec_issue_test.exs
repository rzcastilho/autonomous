defmodule Autonomous.RunSpecIssueTest do
  # async: false — node-global store, app env (:publish_facts) and the
  # fixed-name Coordinator.
  use Autonomous.StoreCase, async: false

  alias Autonomous.{Issue, RepoIdentity}

  @target %{host: "example.com", owner: "test", repo: "ledger"}

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  defp base_repo do
    repo = Path.join(System.tmp_dir!(), "rsi_repo_#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    git!(repo, ["remote", "add", "origin", "git@example.com:test/ledger.git"])
    File.write!(Path.join(repo, "README.md"), "x\n")
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "base"])
    on_exit(fn -> File.rm_rf(repo) end)
    repo
  end

  defp issue(n \\ 42) do
    %Issue{
      number: n,
      title: "Add CSV export",
      body: "Export the ledger.\n",
      labels: ["feature"],
      url: "https://example.com/test/ledger/issues/#{n}"
    }
  end

  defp reader(result, me \\ self()) do
    fn target, n ->
      send(me, {:read, target, n})
      result
    end
  end

  defp never_reader do
    fn _target, _n -> flunk("the issue must not be read") end
  end

  defp never_pr_state, do: fn _ -> flunk("pr_state must not be read") end

  defp opts(repo, extra) do
    [
      repo: repo,
      target_repo: @target,
      issue_reader: reader({:ok, issue(), "main"}),
      pr_state: never_pr_state(),
      owner: self()
    ]
    |> Keyword.merge(extra)
  end

  # SC-003: nothing exists after a refusal.
  defp assert_nothing_created(repo) do
    {branches, 0} = System.cmd("git", ["-C", repo, "branch", "--list", "feature/*"])
    assert String.trim(branches) == ""
    {wts, 0} = System.cmd("git", ["-C", repo, "worktree", "list", "--porcelain"])

    assert wts
           |> String.split("\n", trim: true)
           |> Enum.count(&String.starts_with?(&1, "worktree ")) == 1

    assert {:ok, []} = Autonomous.Store.Query.runs(RepoIdentity.partition(repo))
  end

  setup do
    prior = Application.fetch_env(:autonomous, :publish_facts)

    on_exit(fn ->
      case prior do
        {:ok, v} -> Application.put_env(:autonomous, :publish_facts, v)
        :error -> Application.delete_env(:autonomous, :publish_facts)
      end
    end)

    repo = base_repo()

    # The store partition follows Config.repo/0, not the :repo option.
    prior_repo = Application.fetch_env(:autonomous, :repo)
    Application.put_env(:autonomous, :repo, repo)

    on_exit(fn ->
      case prior_repo do
        {:ok, v} -> Application.put_env(:autonomous, :repo, v)
        :error -> Application.delete_env(:autonomous, :repo)
      end
    end)

    %{repo: repo}
  end

  describe "refusals return before any side effect (FR-005, SC-003)" do
    test "malformed reference", %{repo: repo} do
      for bad <- ["abc", "0", "", "owner/repo#4"] do
        assert Autonomous.run_spec(nil, opts(repo, issue: bad, issue_reader: never_reader())) ==
                 {:error, {:issue, {:malformed, bad}}}
      end

      assert_nothing_created(repo)
    end

    test "pull request URL is refused without a read", %{repo: repo} do
      url = "https://example.com/test/ledger/pull/7"

      assert Autonomous.run_spec(nil, opts(repo, issue: url, issue_reader: never_reader())) ==
               {:error, {:issue, {:pull_request, 7}}}

      assert_nothing_created(repo)
    end

    test "URL of another repository", %{repo: repo} do
      url = "https://example.com/other/ledger/issues/42"

      assert {:error, {:issue, {:other_repository, given, @target}}} =
               Autonomous.run_spec(nil, opts(repo, issue: url, issue_reader: never_reader()))

      assert given == %{host: "example.com", owner: "other", repo: "ledger"}
      assert_nothing_created(repo)
    end

    test "URL of the same repository passes the match", %{repo: repo} do
      url = "HTTPS://example.com/Test/Ledger/issues/42"
      # case-insensitive match → reaches the reader; make the reader refuse
      assert {:error, {:issue, {:not_found, 42}}} =
               Autonomous.run_spec(
                 nil,
                 opts(repo, issue: url, issue_reader: reader({:error, {:not_found, 42}}))
               )

      assert_received {:read, @target, 42}
    end

    test "unsupported remote", %{repo: repo} do
      git!(repo, ["remote", "set-url", "origin", "/srv/git/ledger.git"])

      assert {:error, {:issue, {:unsupported_remote, "/srv/git/ledger.git"}}} =
               Autonomous.run_spec(
                 nil,
                 repo: repo,
                 issue: 42,
                 issue_reader: never_reader(),
                 owner: self()
               )

      assert_nothing_created(repo)
    end

    test "no PR credential keeps the existing preflight error", %{repo: repo} do
      Application.put_env(:autonomous, :publish_facts, %{
        agent: {:keys, 1},
        token?: false,
        login: :absent,
        remote_scheme: :other
      })

      assert {:error, {:preflight, [{:publish_credential_missing, :pr, :no_login}]}} =
               Autonomous.run_spec(nil, opts(repo, issue: 42, issue_reader: never_reader()))

      assert_nothing_created(repo)
    end

    test "a missing push credential alone does not refuse an issue read", %{repo: repo} do
      Application.put_env(:autonomous, :publish_facts, %{
        agent: :unreachable,
        token?: false,
        login: :present,
        remote_scheme: :ssh
      })

      assert {:error, {:issue, {:not_found, 42}}} =
               Autonomous.run_spec(
                 nil,
                 opts(repo, issue: 42, issue_reader: reader({:error, {:not_found, 42}}))
               )
    end

    test "not found, closed, unreadable come from the reader", %{repo: repo} do
      for reason <- [
            {:not_found, 42},
            {:closed, 42},
            {:pull_request, 42},
            {:unreadable, :timeout},
            {:unreadable, {:gh_failed, 1, "boom"}}
          ] do
        assert Autonomous.run_spec(
                 nil,
                 opts(repo, issue: 42, issue_reader: reader({:error, reason}))
               ) ==
                 {:error, {:issue, reason}}
      end

      assert_nothing_created(repo)
    end

    test "duplicate: an unfinished earlier run for the issue blocks", %{repo: repo} do
      link = Issue.link(issue(), "main")

      {:ok, run_id} =
        Autonomous.Store.Writer.open_run(RepoIdentity.partition(repo), %{
          features: [
            %{
              feature_id: "001",
              slug: "x",
              path: "specs/001",
              number: 1,
              group: :ad_hoc,
              created_at: DateTime.utc_now(),
              issue: link
            }
          ],
          settings: %{},
          scope: :ad_hoc,
          layout: %{}
        })

      assert {:error, {:issue, {:already_started, info}}} =
               Autonomous.run_spec(nil, opts(repo, issue: "#42"))

      assert %{feature_id: "001", run_id: ^run_id, status: :pending, pr_url: nil} = info

      # another issue number is not blocked by it
      assert {:error, {:issue, {:not_found, 43}}} =
               Autonomous.run_spec(
                 nil,
                 opts(repo, issue: 43, issue_reader: reader({:error, {:not_found, 43}}))
               )
    end

    test "duplicate: unreadable earlier PR state refuses", %{repo: repo} do
      link = Issue.link(issue(), "main")
      key = RepoIdentity.partition(repo)

      {:ok, run_id} =
        Autonomous.Store.Writer.open_run(key, %{
          features: [
            %{
              feature_id: "001",
              slug: "x",
              path: "specs/001",
              number: 1,
              group: :ad_hoc,
              created_at: DateTime.utc_now(),
              issue: link
            }
          ],
          settings: %{},
          scope: :ad_hoc,
          layout: %{}
        })

      run_key = {key, run_id}
      :ok = Autonomous.Store.Writer.record_feature_terminal(run_key, "001", :done, nil)
      :ok = Autonomous.Store.Writer.record_pr_url(run_key, "001", "https://x/pull/1")
      :ok = Autonomous.Store.Writer.close_run(run_key, :all_done)

      assert {:error, {:issue, {:unreadable, {:pr_state, :timeout}}}} =
               Autonomous.run_spec(
                 nil,
                 opts(repo, issue: 42, pr_state: fn _ -> {:error, :timeout} end)
               )
    end
  end

  # A runner that reports the started feature and then holds the run open, so
  # the stored record can be read while it is in flight.
  defp holding_runner(me) do
    fn feature, _notify ->
      send(me, {:started, feature})
      :ok
    end
  end

  defp stop_on_exit(pid), do: on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

  describe "happy paths (US3 scenarios 1, 3)" do
    test "run_spec(nil, issue: 42) starts from the issue title", %{repo: repo} do
      assert {:ok, pid} =
               Autonomous.run_spec(nil, opts(repo, issue: 42, runner: holding_runner(self())))

      stop_on_exit(pid)

      assert_receive {:started, feature}, 2_000
      assert feature.id == "001"
      assert feature.slug == "add-csv-export"
      assert feature.group == :ad_hoc

      assert %Issue.Link{
               number: 42,
               title: "Add CSV export",
               url: "https://example.com/test/ledger/issues/42",
               default_branch: "main"
             } = feature.issue

      assert_received {:read, @target, 42}
    end

    test "integer, #N, bare number and URL forms resolve to the same issue", %{repo: repo} do
      # Preview shares the whole chain with a start; a real second start for the
      # same issue would (correctly) be refused by the duplicate guard.
      for ref <- [42, "42", "#42", " #42 ", "https://example.com/test/ledger/issues/42"] do
        assert {:ok, %{id: "001", slug: "add-csv-export", issue: 42}} =
                 Autonomous.preview_single_spec(nil, opts(repo, issue: ref))
      end

      assert {:ok, pid} =
               Autonomous.run_spec(
                 nil,
                 opts(repo,
                   issue: "https://example.com/test/ledger/issues/42",
                   runner: holding_runner(self())
                 )
               )

      stop_on_exit(pid)
      assert_receive {:started, feature}, 2_000
      assert feature.issue.number == 42
    end

    test "a description rides along as operator notes; the issue still wins the slug",
         %{repo: repo} do
      assert {:ok, pid} =
               Autonomous.run_spec(
                 "also handle empty ledgers",
                 opts(repo, issue: "#42", runner: holding_runner(self()))
               )

      stop_on_exit(pid)
      assert_receive {:started, feature}, 2_000
      assert feature.slug == "add-csv-export"
      assert feature.issue.number == 42
    end

    test "the stored feature record carries the four link keys", %{repo: repo} do
      assert {:ok, pid} =
               Autonomous.run_spec(nil, opts(repo, issue: 42, runner: holding_runner(self())))

      stop_on_exit(pid)
      assert_receive {:started, _feature}, 2_000

      run_key = Autonomous.Store.current_run_key(RepoIdentity.partition(repo))
      assert {:ok, detail} = Autonomous.Store.run(run_key)
      [row] = detail.features

      assert %{
               number: 42,
               url: "https://example.com/test/ledger/issues/42",
               title: "Add CSV export",
               default_branch: "main"
             } = row.issue

      assert row.group == :ad_hoc
    end
  end

  describe "preview_single_spec/2 (US3 scenario 2)" do
    test "returns the id/slug a start would use, with no side effect", %{repo: repo} do
      assert {:ok, %{id: "001", slug: "add-csv-export", issue: 42}} =
               Autonomous.preview_single_spec(nil, opts(repo, issue: 42))

      assert_received {:read, @target, 42}
      assert_nothing_created(repo)

      assert {:ok, pid} =
               Autonomous.run_spec(nil, opts(repo, issue: 42, runner: holding_runner(self())))

      stop_on_exit(pid)
      assert_receive {:started, feature}, 2_000
      assert {feature.id, feature.slug} == {"001", "add-csv-export"}
    end

    test "refusals come back without side effects", %{repo: repo} do
      assert {:error, {:issue, {:closed, 42}}} =
               Autonomous.preview_single_spec(
                 nil,
                 opts(repo, issue: 42, issue_reader: reader({:error, {:closed, 42}}))
               )

      assert {:error, {:issue, {:malformed, "abc"}}} =
               Autonomous.preview_single_spec(nil, opts(repo, issue: "abc"))

      assert_nothing_created(repo)
    end

    test "without :issue it is unchanged" do
      assert {id, slug} = Autonomous.preview_single_spec("Add a health check endpoint", [])
      assert is_binary(id) and slug == "add-a-health-check-endpoint"
      assert Autonomous.preview_single_spec("   ", []) == nil
    end
  end

  describe "other entry points never take :issue (contracts/facade-api.md)" do
    test "run/1 refuses it" do
      assert {:error, {:unsupported_option, :issue}} = Autonomous.run(issue: 42)
    end

    test "resume/2 and continue_run/1 refuse it" do
      assert {:error, {:unsupported_option, :issue}} = Autonomous.resume("001", issue: 42)
      assert {:error, {:unsupported_option, :issue}} = Autonomous.continue_run(issue: 42)
    end

    test "specs list :issue only on the single-spec functions" do
      {:ok, specs} = Code.Typespec.fetch_specs(Autonomous)
      names = for {{name, arity}, _} <- specs, do: {name, arity}
      assert {:run_spec, 2} in names
      assert {:preview_single_spec, 2} in names
    end
  end

  describe "unchanged paths (FR-007, FR-016)" do
    test "blank description with no issue is still :empty_description" do
      assert Autonomous.run_spec("   ", []) == {:error, :empty_description}
      assert Autonomous.run_spec(nil, []) == {:error, :empty_description}
      assert Autonomous.run_spec(nil, issue: nil) == {:error, :empty_description}
    end

    test "free text still starts a run and never reads an issue" do
      me = self()

      runner = fn feature, notify ->
        send(me, {:started, feature.id, feature.issue})
        notify.(feature.id, :done, nil)
      end

      {:ok, pid} =
        Autonomous.run_spec("Add a health check endpoint",
          repo: "/no/such/repo/#{System.unique_integer([:positive])}",
          runner: runner,
          owner: me,
          issue_reader: never_reader()
        )

      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
      assert_receive {:started, "001", nil}, 2_000
    end
  end
end
