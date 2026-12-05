defmodule Autonomous.ResumeRunTest do
  # async: false — real-named Coordinator/Ledger + global :transcript_root app
  # env, plus the shared store (StoreCase clears tables per test).
  use Autonomous.StoreCase, async: false

  alias Autonomous.{
    Coordinator,
    FakeAcp,
    Feature,
    Layout,
    Ledger,
    RepoIdentity,
    RunContext,
    Worktree
  }

  @coordinator Autonomous.Coordinator

  setup do
    root = Path.join(System.tmp_dir!(), "rr_#{System.unique_integer([:positive])}")
    prev = Application.get_env(:autonomous, :transcript_root)
    Application.put_env(:autonomous, :transcript_root, root)

    prev_autonomous = Application.get_env(:autonomous, :autonomous_root)
    Application.put_env(:autonomous, :autonomous_root, root)

    stop_coordinator()

    on_exit(fn ->
      stop_coordinator()
      File.rm_rf(root)
      if prev, do: Application.put_env(:autonomous, :transcript_root, prev)

      if prev_autonomous,
        do: Application.put_env(:autonomous, :autonomous_root, prev_autonomous),
        else: Application.delete_env(:autonomous, :autonomous_root)
    end)

    %{root: root}
  end

  defp stop_coordinator do
    case Process.whereis(@coordinator) do
      nil -> :ok
      pid -> GenServer.stop(pid, :normal)
    end
  end

  defp feat(id, number \\ nil),
    do: %Feature{
      id: id,
      number: number || String.to_integer(id),
      slug: "f#{id}",
      path: "#{id}.md"
    }

  defp capturing_runner(test_pid) do
    fn feature, notify -> send(test_pid, {:started, feature.id, notify}) end
  end

  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  defp put_repo(repo) do
    prev = Application.get_env(:autonomous, :repo)
    Application.put_env(:autonomous, :repo, repo)

    on_exit(fn ->
      if prev,
        do: Application.put_env(:autonomous, :repo, prev),
        else: Application.delete_env(:autonomous, :repo)
    end)
  end

  # ---- store fixtures (018) --------------------------------------------------

  defp open_run(repo, layout, features, context, sources \\ nil) do
    repo_id = RepoIdentity.partition(repo)

    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features:
          Enum.map(
            features,
            &%{
              feature_id: &1.id,
              slug: &1.slug,
              path: &1.path,
              number: &1.number,
              group: &1.group,
              created_at: &1.created_at
            }
          ),
        settings: RunContext.to_map(context),
        sources: sources,
        scope: :ad_hoc,
        layout: layout
      })

    {repo_id, run_id}
  end

  defp minimal_attempt(feature_id, phase) do
    now = DateTime.utc_now()

    %{
      feature_id: feature_id,
      phase: phase,
      ordinal: 1,
      step: 1,
      label: Atom.to_string(phase),
      started_at: now,
      ended_at: now,
      duration_ms: 0,
      outcome: :ok,
      model: "sonnet",
      cost_usd: 0.0,
      cost_kind: :estimate,
      session_id: nil,
      error: nil
    }
  end

  # Builds a real git repo (no `%Layout{}` durable evidence needed anymore —
  # the store carries it), commits a boundary proving `id` finished, and
  # points `Config.repo/0` at it. Returns the `%Layout{}` for `open_run/4`.
  defp done_layout(id) do
    repo = Path.join(System.tmp_dir!(), "rr_repo_#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@example.com"])
    git!(repo, ["config", "user.name", "Tester"])
    File.write!(Path.join(repo, "README.md"), "base\n")
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "base"])
    git!(repo, ["remote", "add", "origin", "https://example.com/resume-run.git"])
    git!(repo, ["checkout", "-q", "-b", "feature/#{id}-f#{id}"])
    File.write!(Path.join(repo, "work.txt"), "done\n")
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "speckit: #{id} checkpoint after converge"])
    git!(repo, ["checkout", "-q", "main"])
    on_exit(fn -> File.rm_rf(repo) end)

    put_repo(repo)

    {:ok, segment} = RepoIdentity.resolve(repo)
    {:ok, layout} = Layout.build(repo, segment, :ad_hoc)
    layout
  end

  # A non-PR (:ad_hoc) done-signal for an already-open run — a converge
  # phase attempt whose transcript carries the ready marker, still recorded
  # `:pending` (`store_recorded_status/1` derives `:running` from the
  # attempt's presence alone).
  defp seed_converge_marker(run_key, feature_id) do
    :ok =
      Writer.record_phase_attempt(run_key, %{
        attempt: minimal_attempt(feature_id, :converge),
        transcript: "Tests green.\n\n## CONVERGE: READY\n"
      })
  end

  # ---- mixed-state resume (T022) --------------------------------------------

  test "resume_run/1 does not re-run :done, releases the rest strictly in ascending numeric order" do
    layout = done_layout("001")
    on_exit(fn -> File.rm_rf(layout.worktree_root) end)

    features = [feat("001"), feat("002"), feat("003"), feat("004")]
    context = %RunContext{}

    run_key =
      open_run(Application.get_env(:autonomous, :repo), layout, features, context)

    seed_converge_marker(run_key, "001")

    me = self()
    assert {:ok, pid} = Autonomous.resume_run(runner: capturing_runner(me), owner: me)
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    refute_received {:started, "001", _}

    # 019: one feature runs at a time, in ascending numeric order — there is
    # no dependency fan-out anymore (`Release.next/3` rule 3/4), so "002"
    # alone releases first, then "003", then "004", strictly in sequence.
    assert_receive {:started, "002", n2}, 1_000
    refute_received {:started, "003", _}
    refute_received {:started, "004", _}
    n2.("002", :done, nil)

    assert_receive {:started, "003", n3}, 1_000
    refute_received {:started, "004", _}
    n3.("003", :done, nil)

    assert_receive {:started, "004", n4}, 1_000
    n4.("004", :done, nil)

    assert_receive {:run_complete, report}, 1_000
    assert Enum.sort(report.done) == ["001", "002", "003", "004"]
  end

  # ---- fail-loud: missing/damaged run record (T023) --------------------------

  test "resume_run/1 with no run recorded returns {:error, :no_manifest} and starts no Coordinator" do
    assert {:error, :no_manifest} = Autonomous.resume_run()
    assert Process.whereis(@coordinator) == nil
  end

  # 018: a damaged row (`Records.decode/2`'s shape-mismatch branch) can no
  # longer be produced by a legitimate write — Mnesia enforces record arity
  # against the table's declared attributes at write time, unlike a plain
  # JSON file. That decode branch is covered directly at the unit level in
  # `test/autonomous/store/records_test.exs`; nothing end-to-end
  # can reach it anymore.

  # ---- active-run guard (T024) -----------------------------------------------

  test "a live unfinished Coordinator already running refuses resume_run/1 without :force, and :force proceeds" do
    layout = done_layout("999-guard")
    on_exit(fn -> File.rm_rf(layout.worktree_root) end)
    repo = Application.get_env(:autonomous, :repo)

    open_run(repo, layout, [feat("001")], %RunContext{})

    # Simulate an active, unfinished run: a runner that never notifies.
    {:ok, blocking_pid} =
      Coordinator.start_link(
        features: [feat("999")],
        runner: fn _feature, _notify -> :ok end,
        name: @coordinator
      )

    assert {:error, {:active_run, ^blocking_pid}} = Autonomous.resume_run()
    # not clobbered — still alive, still the same pid.
    assert Process.alive?(blocking_pid)
    assert Process.whereis(@coordinator) == blocking_pid

    me = self()

    assert {:ok, new_pid} =
             Autonomous.resume_run(runner: capturing_runner(me), owner: me, force: true)

    on_exit(fn -> if Process.alive?(new_pid), do: GenServer.stop(new_pid) end)
    assert new_pid != blocking_pid
    refute Process.alive?(blocking_pid)
  end

  # ---- 026 US2: a worker-only active run guards resume_run/1 too ------------

  # Mirrors supersession_drain_test.exs's stub worker — polls the same
  # boundary predicate a real phase/chunk/remediation site would, never
  # killed from outside.
  defp drain_aware_worker(me) do
    send(me, :worker_running)
    wait_for_worker_drain(me)
  end

  defp wait_for_worker_drain(me) do
    if Autonomous.Workers.drain_requested?() do
      send(me, :worker_drained)
    else
      Process.sleep(20)
      wait_for_worker_drain(me)
    end
  end

  test "resume_run/1 refuses with {:error, {:active_run, worker_pid}} when only a worker is alive (no Coordinator), and starts no work (AS1, FR-005, SC-004)" do
    layout = done_layout("998-worker-guard")
    on_exit(fn -> File.rm_rf(layout.worktree_root) end)
    repo = Application.get_env(:autonomous, :repo)

    run_key = open_run(repo, layout, [feat("998")], %RunContext{})

    me = self()
    {:ok, worker_pid} = Autonomous.Workers.spawn(run_key, "998", fn -> drain_aware_worker(me) end)
    assert_receive :worker_running, 2_000
    refute Process.whereis(@coordinator)

    assert {:error, {:active_run, ^worker_pid}} =
             Autonomous.resume_run(runner: capturing_runner(me))

    refute_received {:started, _, _}
    assert Process.alive?(worker_pid)

    Process.exit(worker_pid, :kill)
  end

  test "resume_run/1 :force drains the worker first, then proceeds (AS3, FR-006)" do
    layout = done_layout("997-worker-force")
    on_exit(fn -> File.rm_rf(layout.worktree_root) end)
    repo = Application.get_env(:autonomous, :repo)

    run_key = open_run(repo, layout, [feat("997")], %RunContext{})

    me = self()
    {:ok, worker_pid} = Autonomous.Workers.spawn(run_key, "997", fn -> drain_aware_worker(me) end)
    assert_receive :worker_running, 2_000

    assert {:ok, new_pid} =
             Autonomous.resume_run(runner: capturing_runner(me), owner: me, force: true)

    on_exit(fn -> if Process.alive?(new_pid), do: GenServer.stop(new_pid) end)

    # resume_run/1's guard drains synchronously before anything else runs, so
    # by the time it returns the worker has already observed the request and
    # exited on its own — never killed from outside.
    assert_received :worker_drained
    refute Process.alive?(worker_pid)
    assert_receive {:started, "997", _notify}, 1_000
  end

  # ---- recorded context reapply, not live Config (T025) ----------------------
  #
  # 019 retired `:max_concurrency` (and the `Coordinator` `cap`/`set_cap/2`
  # it drove) — one-at-a-time release is now structural (`Release.next/3`
  # rule 3), not a configured cap, so there is no "recorded cap wins over a
  # differing live Config cap" scenario left to prove; sequential release is
  # unconditionally exercised by every test in this file (e.g. immediately
  # above) and by `coordinator_test.exs`/`release_test.exs` directly. What
  # remains meaningful here is that the run's other recorded settings
  # (`plan_stack`/`pr_base`/`pr_remote`) come from the STORE, not
  # live `Config` — `run_context_test.exs`/`resume_test.exs` already cover
  # `RunContext.merge/2`'s precedence directly; this proves it end-to-end
  # through `resume_run/1` specifically.
  test "the resumed run re-executes under the run's recorded plan_stack/pr_base/pr_remote, not live Config" do
    layout = done_layout("999-cap")
    on_exit(fn -> File.rm_rf(layout.worktree_root) end)
    repo = Application.get_env(:autonomous, :repo)

    context = %RunContext{
      plan_stack: ["research", "plan"],
      pr_base: "develop",
      pr_remote: "upstream"
    }

    run_key = open_run(repo, layout, [feat("001"), feat("002"), feat("003")], context)

    me = self()
    assert {:ok, pid} = Autonomous.resume_run(runner: capturing_runner(me), owner: me)
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    assert_receive {:started, first_id, n1}, 1_000
    refute_received {:started, _, _}

    n1.(first_id, :done, nil)
    assert_receive {:started, second_id, n2}, 1_000
    refute_received {:started, _, _}
    n2.(second_id, :done, nil)

    assert_receive {:started, third_id, n3}, 1_000
    n3.(third_id, :done, nil)

    assert_receive {:run_complete, report}, 1_000
    assert Enum.sort(report.done) == ["001", "002", "003"]

    assert {:ok, detail} = Store.run(run_key)
    refute Map.has_key?(detail.settings, "budget_usd")
    assert detail.settings["plan_stack"] == ["research", "plan"]
    assert detail.settings["pr_base"] == "develop"
    assert detail.settings["pr_remote"] == "upstream"
  end

  # ---- setting sources on resume (059, T029) ---------------------------------

  describe "setting sources recorded on resume" do
    setup do
      prev = Application.get_env(:autonomous, :run_defaults)

      on_exit(fn ->
        if prev,
          do: Application.put_env(:autonomous, :run_defaults, prev),
          else: Application.delete_env(:autonomous, :run_defaults)
      end)

      :ok
    end

    defp resume_and_finish(opts \\ []) do
      me = self()
      assert {:ok, pid} = Autonomous.resume_run([runner: capturing_runner(me), owner: me] ++ opts)
      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
      assert_receive {:started, id, notify}, 1_000
      notify.(id, :done, nil)
      assert_receive {:run_complete, _report}, 1_000
    end

    test "record-taken keys become recorded, fell-through keys file or default, settings untouched" do
      layout = done_layout("999-src")
      on_exit(fn -> File.rm_rf(layout.worktree_root) end)
      repo = Application.get_env(:autonomous, :repo)

      {:ok, snapshot} =
        Autonomous.RunDefaults.decode(
          Jason.encode!(%{"version" => 1, "run" => %{"clarify" => %{"max_rounds" => 2}}})
        )

      Application.put_env(:autonomous, :run_defaults, snapshot)

      context = %RunContext{plan_stack: ["a"], auto_remediation_threshold: "high"}
      run_key = open_run(repo, layout, [feat("001")], context, %{"plan_stack" => "file"})
      {:ok, before} = Store.run(run_key)

      resume_and_finish()

      {:ok, detail} = Store.run(run_key)
      assert detail.settings == before.settings
      assert detail.sources["plan_stack"] == "recorded"
      assert detail.sources["auto_remediation_threshold"] == "recorded"
      # recorded nil, declared by the file snapshot
      assert detail.sources["clarify_max_rounds"] == "file"
      # recorded nil, no file value
      assert detail.sources["auto_remediation_model"] == "default"
      refute Map.has_key?(detail.sources, "pr_base")
    end

    test "an explicit option leaves the stored entry as is" do
      layout = done_layout("999-opt")
      on_exit(fn -> File.rm_rf(layout.worktree_root) end)
      repo = Application.get_env(:autonomous, :repo)

      context = %RunContext{plan_stack: ["a"], clarify_max_rounds: 3}

      run_key =
        open_run(repo, layout, [feat("001")], context, %{
          "plan_stack" => "file",
          "clarify_max_rounds" => "run_option"
        })

      resume_and_finish(clarify_max_rounds: 1)

      {:ok, detail} = Store.run(run_key)
      assert detail.sources["clarify_max_rounds"] == "run_option"
      assert detail.sources["plan_stack"] == "recorded"
    end
  end

  # ---- detect-only (T026) ----------------------------------------------------

  test "resumable_run/0 reports the reconciled summary and starts no Coordinator process" do
    layout = done_layout("001")
    on_exit(fn -> File.rm_rf(layout.worktree_root) end)
    repo = Application.get_env(:autonomous, :repo)

    run_key =
      open_run(repo, layout, [feat("001"), feat("002")], %RunContext{})

    seed_converge_marker(run_key, "001")

    # `002` has no durable evidence at all (no git branch/checkpoint), so it
    # reconciles to :pending — same "never actually progressed" conclusion
    # the pre-014 crash-recovery mapping reached, now derived from
    # repository evidence instead of assumed from a status string alone.
    assert {:ok, summary} = Autonomous.resumable_run()
    assert summary.statuses == %{"001" => :done, "002" => :pending}
    assert Process.whereis(@coordinator) == nil
  end

  test "resumable_run/0 returns :none when every feature is terminal/diverted" do
    layout = done_layout("001")
    on_exit(fn -> File.rm_rf(layout.worktree_root) end)
    repo = Application.get_env(:autonomous, :repo)

    run_key =
      open_run(repo, layout, [feat("001"), feat("002")], %RunContext{})

    :ok = Writer.record_feature_terminal(run_key, "001", :done, :test_fixture, [])
    :ok = Writer.record_feature_terminal(run_key, "002", :escalated, :test_fixture, [])

    assert :none = Autonomous.resumable_run()
    assert Process.whereis(@coordinator) == nil
  end

  test "resumable_run/0 returns {:error, :no_manifest} when nothing is recorded" do
    assert {:error, :no_manifest} = Autonomous.resumable_run()
  end

  # ---- cost continuity across a crash (T036-T037, US3, FR-012/013) -----------

  test "resume_run/1 restores committed spend from the run's cost-entry roll-up, not zero" do
    # T040: `restore_ledger/1` restores an ABSOLUTE figure — the run's own
    # cost-entry roll-up, not a delta onto whatever this (shared, per-test-file)
    # `Ledger` process already committed from an earlier test — so the
    # target is the roll-up itself, and `Ledger.restore/2`'s own
    # `max(committed, recorded)` monotonicity is what "not zero" asserts.
    # 039: the recorded spend is informational — far above any former
    # budget, it still releases the feature.
    target = 7.0

    layout = done_layout("001-spend")
    on_exit(fn -> File.rm_rf(layout.worktree_root) end)
    repo = Application.get_env(:autonomous, :repo)

    run_key =
      open_run(repo, layout, [feat("001")], %RunContext{})

    :ok =
      Writer.record_phase_attempt(run_key, %{
        attempt: minimal_attempt("001", :specify),
        cost: %{amount_usd: 7.0, kind: :estimate}
      })

    me = self()
    assert {:ok, pid} = Autonomous.resume_run(runner: capturing_runner(me), owner: me)
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    assert Ledger.spent(Ledger) >= target

    assert_receive {:started, "001", n1}, 1_000
    n1.("001", :done, nil)
    assert_receive {:run_complete, report}, 1_000
    assert report.done == ["001"]
  end

  # ---- 025 US1: whole-run resume dispatches at the checkpoint, not the trail

  # Reports a critical finding for `/speckit-analyze` (so an illegitimate
  # rewind to `:analyze` is loudly distinguishable from the correct resume at
  # `:implement` — `:escalated` vs `:done`), and otherwise drives the chunked
  # `:implement` loop like `chunk_runner_test.exs`: checks off the scoped
  # task-phase's own task and writes a real source file so the artifact gate
  # sees genuine implementation changes. Dispatching an already-complete
  # task-phase is a hard bug, reported as a failed turn rather than silently
  # succeeding.
  defp checkpoint_first_scenario(illegal_phases) do
    illegal =
      for n <- illegal_phases do
        %{
          match: ~s(Implement ONLY the tasks in "Phase #{n}:),
          steps: [],
          prompt_error: "illegal redispatch of already-complete task-phase #{n}"
        }
      end

    analyze =
      ~s({"summary":"should never run","findings":[{"severity":"critical","title":"bad"}]})

    %{
      rules:
        illegal ++
          [
            %{
              match: "/speckit-analyze",
              steps: [%{text: analyze}, %{usage: %{cost: 0.05}}]
            },
            %{
              match: "Implement ONLY the tasks in",
              steps: [%{check_off: "scoped"}, %{text: "done"}, %{usage: %{cost: 0.1}}]
            }
          ],
      sessions: [%{steps: [%{text: "done"}, %{usage: %{cost: 0.1}}]}]
    }
  end

  defp checkpoint_first_git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  # A real, scaffolded repo (`.specify`/`.claude`, required by `Worktree.create`
  # for a genuine — not faked — dispatch) with a structured, multi-task-phase
  # `tasks.md`, mirroring `resume_test.exs`'s "chunked implement resume"
  # fixtures. `complete` marks which task-phase numbers start pre-checked.
  defp checkpoint_first_chunked_repo(feature, phases, complete) do
    repo = Path.join(System.tmp_dir!(), "rr_ckpt_repo_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(repo, ".specify/memory"))
    File.write!(Path.join(repo, ".specify/memory/constitution.md"), "# C\n")
    File.mkdir_p!(Path.join(repo, ".claude/skills"))
    File.write!(Path.join(repo, ".claude/skills/.gitkeep"), "")
    File.write!(Path.join(repo, ".claude/settings.json"), "{}")

    spec_dir = Path.join(repo, "specs/#{Feature.spec_id(feature)}-#{feature.slug}")
    File.mkdir_p!(spec_dir)

    body =
      Enum.map_join(phases, "\n", fn {n, title} ->
        mark = if n in complete, do: "X", else: " "
        "## Phase #{n}: #{title}\n\n- [#{mark}] T00#{n} #{title} task\n"
      end)

    File.write!(Path.join(spec_dir, "tasks.md"), "# Tasks\n\n" <> body)

    checkpoint_first_git!(repo, ["init", "-q", "-b", "main"])
    checkpoint_first_git!(repo, ["config", "user.email", "t@e.com"])
    checkpoint_first_git!(repo, ["config", "user.name", "T"])
    checkpoint_first_git!(repo, ["remote", "add", "origin", "git@example.com:test/ckpt.git"])
    checkpoint_first_git!(repo, ["add", "-A"])
    checkpoint_first_git!(repo, ["commit", "-q", "-m", "base"])
    on_exit(fn -> File.rm_rf(repo) end)
    repo
  end

  describe "025 US1: whole-run resume dispatches at the checkpoint, not the trail" do
    setup do
      FakeAcp.configure(checkpoint_first_scenario([]))
      on_exit(&FakeAcp.reset/0)

      :ok
    end

    # SC-001 (contracts/reconcile-checkpoint-first.md §4 worked case 1): a
    # checkpoint naming `:implement` (task-phase 3) beside a trail whose
    # newest boundary commit is `:tasks` — two phases behind. Before 025,
    # `resume_run/1`'s dispatch derived the resume phase from the trail alone
    # (`phase_after(:tasks) == :analyze`), rewinding a feature interrupted
    # mid-implement and re-running `:analyze`. the fake agent reports
    # a critical finding for any `:analyze` dispatch, so a regression surfaces
    # as `report.escalated == [id]` instead of `report.done == [id]`.
    test "a feature interrupted mid-implement resumes at :implement, not :analyze (the defect)" do
      # A numeric id, like every real feature id (`Backlog`/`SingleSpec`) —
      # `Feature.spec_id/1`'s auto-allocation fallback (`ensure_spec_number/3`)
      # only fires for an UNALLOCATED feature; recording the spec_number up
      # front (mirrors production's `run_fresh/6` invariant, feature 022)
      # keeps the worktree path/branch this fixture creates and the one
      # `resume_run/1`'s real dispatch resolves byte-identical.
      id = "#{System.unique_integer([:positive, :monotonic])}"
      n = String.to_integer(id)
      feature = %{feat(id, n) | spec_number: n}

      phases = [
        {"1", "Setup"},
        {"2", "Core"},
        {"3", "Widgets"},
        {"4", "Gadgets"},
        {"5", "Polish"}
      ]

      repo = checkpoint_first_chunked_repo(feature, phases, ["1", "2"])
      FakeAcp.configure(checkpoint_first_scenario(["1", "2"]))
      put_repo(repo)

      {:ok, segment} = RepoIdentity.resolve(repo)
      {:ok, layout} = Layout.build(repo, segment, :ad_hoc)

      {:ok, wt} = Worktree.create(feature, repo: repo, worktree_root: layout.worktree_root)

      # The trail: a single boundary commit proving only :tasks completed —
      # two phases behind the checkpoint's :analyze completed-through.
      checkpoint_first_git!(wt.path, [
        "commit",
        "--allow-empty",
        "-q",
        "-m",
        "speckit: #{id} checkpoint after tasks"
      ])

      run_key = open_run(repo, layout, [feature], %RunContext{})
      :ok = Writer.record_spec_number(run_key, id, n)

      :ok =
        Writer.record_checkpoint(run_key, id, %{
          phase: :implement,
          last_completed_phase: :analyze,
          status: :in_progress,
          reason: nil,
          session_id: "s1",
          implement_chunk: %{
            ordinal: 3,
            number: "3",
            title: "Widgets",
            total: 5,
            sessions_used: 0,
            ceiling: 14,
            scope: :task_phase
          }
        })

      me = self()

      fake_publisher = fn feature, _base -> {:ok, "https://example/pr/#{feature.id}"} end

      assert {:ok, pid} = Autonomous.resume_run(owner: me, publisher: fake_publisher)
      on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

      assert_receive {:run_complete, report}, 30_000
      assert report.done == [id]
      assert report.escalated == []

      {:ok, detail} = Store.run(run_key)
      phases_seen = detail.features |> hd() |> Map.fetch!(:phase_attempts) |> Enum.map(& &1.phase)

      # A resume-triggered rewind would re-run :analyze (and land on
      # :escalated, asserted above) instead of dispatching straight to the
      # chunked implement loop.
      refute :analyze in phases_seen
      assert :implement_chunk in phases_seen
    end
  end

  # ---- a never-started feature with no target scaffold (T027, integration) --

  @tag :integration
  test "a never-started feature whose target repo lacks the .specify/.claude scaffold fails loud without crashing the rest of the run" do
    id = "rr#{System.unique_integer([:positive, :monotonic])}"

    # The repo must keep a *resolvable identity* — `read_current_run/0`
    # locates the store's slot by `RepoIdentity.partition/1`. What this test
    # breaks is the thing it is actually about: the target repo is bare of
    # the committed `.specify/`/`.claude/` scaffold `Worktree.create`
    # asserts, so the feature fails loud (no checkpoint, no branch — a
    # never-released feature reconciles to plain `:pending` and dispatches
    # through `run_fresh/6`) while the run itself drains normally.
    repo = Path.join(System.tmp_dir!(), "rr_gone_#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["remote", "add", "origin", "https://example.com/acme/gone-#{id}.git"])
    on_exit(fn -> File.rm_rf(repo) end)
    put_repo(repo)

    {:ok, segment} = RepoIdentity.resolve(repo)
    {:ok, layout} = Layout.build(repo, segment, {:breakdown, "pkg"})

    open_run(repo, layout, [feat(id, 1)], %RunContext{})

    me = self()
    assert {:ok, pid} = Autonomous.resume_run(owner: me)
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    assert_receive {:run_complete, report}, 5_000
    assert report.failed == [id]
  end
end
