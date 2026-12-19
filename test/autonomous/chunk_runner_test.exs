defmodule Autonomous.ChunkRunnerTest do
  # async: false — the fake ACP agent is installed through the global :jido_harness provider config.
  use ExUnit.Case, async: false

  alias Jido.{AgentServer, Signal}
  alias Autonomous.{ChunkRunner, FakeAcp, Feature, FeatureAgent, Ledger, Worktree}

  # What the (fake) agent does per launched chunk session. `check_off: "scoped"` inspects the
  # scoped prompt for "Phase <n>:" and checks off that task-phase's own task in the real
  # tasks.md (plus a source file) — a stand-in for the agent doing the scoped work, so the
  # chunk loop's cursor genuinely advances as it would against a real agent.
  @success_tail [%{text: "done"}, %{usage: %{cost: 0.1}}]
  @ok %{steps: [%{check_off: "scoped"} | @success_tail]}

  # A Bash command the CLI moved to the background: the session ends on it, never read back.
  @background %{
    steps: [
      %{
        tool_call: %{
          id: "b1",
          name: "Bash",
          kind: "execute",
          input: %{command: "npm run test:e2e"}
        }
      },
      %{
        tool_result: %{
          id: "b1",
          status: "completed",
          output:
            "Command did not complete within its 600s timeout and was moved to the background (ID: bgx1). " <>
              "Output is being written to: /tmp/bgx1.output"
        }
      },
      %{text: "waiting"},
      %{usage: %{cost: 0.1}}
    ]
  }

  defp scenario(:default), do: %{sessions: [@ok]}

  # Ticks the scoped task-phase's task but writes NO source file — a task phase whose tasks
  # are all manual checkpoints, or a re-run of one whose code another session already committed.
  defp scenario(:checkpoint_only),
    do: %{sessions: [%{steps: [%{check_off: "scoped_tick_only"} | @success_tail]}]}

  # A clean, deterministic (non-transient) failure — no known transient marker in the text.
  defp scenario(:terminal_error),
    do: %{sessions: [%{steps: [], prompt_error: "invalid tool arguments for Edit"}]}

  # A stand-in for the mod-player incident's target-side hook: the session itself moves HEAD
  # off the orchestrator's branch (027, US2), then reports a perfectly successful transcript.
  defp scenario(:branch_drift),
    do: %{sessions: [%{steps: [%{shell: ["git", "checkout", "-b", "other"]} | @success_tail]}]}

  # 063: the session cannot proceed in the fixed environment and says so in this feature's spec.md.
  defp scenario(:missing_dependency) do
    steps = [
      %{
        append_file: %{
          path: "specs/001-fake/spec.md",
          content: "# 001\n\n## NEEDS HUMAN\n\n- `libpq-dev` — headers for psycopg\n"
        }
      }
      | @success_tail
    ]

    %{sessions: [%{steps: steps}]}
  end

  defp scenario(:missing_capability) do
    steps = [
      %{
        append_file: %{
          path: "specs/001-fake/spec.md",
          content: "# 001\n\n## NEEDS HUMAN\n\n- `playwright` — e2e\n"
        }
      }
      | @success_tail
    ]

    %{sessions: [%{steps: steps}]}
  end

  # 032: strands on a backgrounded Bash command until the prompt carries the corrective note.
  defp scenario(:background_once),
    do: %{sessions: [@background], rules: [Map.put(@ok, :match, "Retry note")]}

  defp scenario(:background_always), do: %{sessions: [@background]}

  defp use_scenario(name), do: FakeAcp.configure(scenario(name))

  setup do
    use_scenario(:default)
    on_exit(&FakeAcp.reset/0)

    root = Path.join(System.tmp_dir!(), "chunk_runner_#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    System.cmd("git", ["init"], cd: root)
    System.cmd("git", ["config", "user.email", "t@t"], cd: root)
    System.cmd("git", ["config", "user.name", "t"], cd: root)

    tasks_path = Path.join(root, "specs/001-fake/tasks.md")
    File.mkdir_p!(Path.dirname(tasks_path))

    File.write!(tasks_path, """
    # Tasks: Fake

    ## Phase 1: Setup

    - [ ] T001 first thing

    ## Phase 2: Core

    - [ ] T002 second thing

    ## Phase 3: Polish

    - [ ] T003 third thing
    """)

    System.cmd("git", ["add", "-A"], cd: root)
    System.cmd("git", ["commit", "-m", "seed"], cd: root)
    # A real `main` plus a real feature branch forked from it: the roll-up
    # artifact gate anchors on `merge-base(branch, pr_base)`, so a fictional
    # branch name would silently exercise only its fallback.
    System.cmd("git", ["branch", "-M", "main"], cd: root)
    System.cmd("git", ["checkout", "-q", "-b", "feature/001-fake"], cd: root)

    on_exit(fn -> File.rm_rf(root) end)

    feature = %Feature{id: "001", number: 1, slug: "fake", path: "specs/001-fake/spec.md"}
    worktree = %Worktree{path: root, branch: "feature/001-fake", repo: root, feature_id: "001"}

    {:ok, pid} =
      AgentServer.start_link(
        agent: FeatureAgent,
        id: "chunkrunner-test-#{System.unique_integer([:positive])}",
        register_global: false
      )

    {:ok, _} =
      AgentServer.call(
        pid,
        Signal.new!(
          "feature.init",
          %{
            feature: feature,
            worktree: worktree,
            ledger: nil,
            layout: nil,
            phase: :implement,
            resume_prompt: nil,
            remediation_prompt: nil,
            remediation_model: nil
          }
        ),
        5_000
      )

    %{root: root, feature: feature, worktree: worktree, pid: pid}
  end

  defp ctx(vals), do: Map.merge(%{layout: nil, timeout: 5_000, step: 6, ledger: nil}, vals)

  defp captured_prompts, do: FakeAcp.prompts()

  # A standalone repo + agent for tests that need a task-phase shape the
  # shared `setup` fixture doesn't have (multiple tasks in one task-phase) —
  # deliberately not reusing the outer `setup`'s single-task-per-phase fixture
  # so those tests stay unaffected.
  defp start_custom_repo(tasks_md) do
    root = Path.join(System.tmp_dir!(), "chunk_runner_#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    System.cmd("git", ["init"], cd: root)
    System.cmd("git", ["config", "user.email", "t@t"], cd: root)
    System.cmd("git", ["config", "user.name", "t"], cd: root)

    tasks_path = Path.join(root, "specs/001-fake/tasks.md")
    File.mkdir_p!(Path.dirname(tasks_path))
    File.write!(tasks_path, tasks_md)

    System.cmd("git", ["add", "-A"], cd: root)
    System.cmd("git", ["commit", "-m", "seed"], cd: root)
    System.cmd("git", ["branch", "-M", "main"], cd: root)
    System.cmd("git", ["checkout", "-q", "-b", "feature/001-fake"], cd: root)

    on_exit(fn -> File.rm_rf(root) end)

    feature = %Feature{id: "001", number: 1, slug: "fake", path: "specs/001-fake/spec.md"}
    worktree = %Worktree{path: root, branch: "feature/001-fake", repo: root, feature_id: "001"}

    {:ok, pid} =
      AgentServer.start_link(
        agent: FeatureAgent,
        id: "chunkrunner-test-#{System.unique_integer([:positive])}",
        register_global: false
      )

    {:ok, _} =
      AgentServer.call(
        pid,
        Signal.new!("feature.init", %{
          feature: feature,
          worktree: worktree,
          ledger: nil,
          layout: nil,
          phase: :implement,
          resume_prompt: nil,
          remediation_prompt: nil,
          remediation_model: nil
        }),
        5_000
      )

    %{root: root, feature: feature, worktree: worktree, pid: pid}
  end

  defp three_phase_tasks_md(phase1_task_count) do
    phase1_tasks =
      for n <- 1..phase1_task_count, into: "", do: "- [ ] T01#{n} phase-1 task #{n}\n"

    """
    # Tasks: Fake

    ## Phase 1: Setup

    #{phase1_tasks}
    ## Phase 2: Core

    - [ ] T002 second thing

    ## Phase 3: Polish

    - [ ] T003 third thing
    """
  end

  test "dispatches one scoped session per task-phase, in order, and completes",
       %{root: root, feature: feature, worktree: worktree, pid: pid} do
    agent = ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree}))

    assert agent.state.last_outcome == :ok
    assert agent.state.terminal_reason == nil
    assert agent.state.last_signals == %{}

    prompts = captured_prompts()
    assert length(prompts) == 3
    assert Enum.at(prompts, 0) =~ ~s(Phase 1: Setup)
    assert Enum.at(prompts, 1) =~ ~s(Phase 2: Core)
    assert Enum.at(prompts, 2) =~ ~s(Phase 3: Polish)

    content = File.read!(Path.join(root, "specs/001-fake/tasks.md"))
    assert content =~ "[X] T001"
    assert content =~ "[X] T002"
    assert content =~ "[X] T003"

    {log, 0} = System.cmd("git", ["-C", root, "log", "--format=%s"])
    subjects = String.split(log, "\n", trim: true)
    assert "speckit: 001 implement task-phase 1/3 Setup" in subjects
    assert "speckit: 001 implement task-phase 2/3 Core" in subjects
    assert "speckit: 001 implement task-phase 3/3 Polish" in subjects

    # task-phase commits must never look like Recovery.Evidence's phase-boundary
    # commits (research R5) — see recovery/evidence_test.exs for the direct
    # regex assertion against Evidence itself.
    refute Enum.any?(subjects, &Regex.match?(~r/^speckit: \S+ checkpoint after \w+$/, &1))
  end

  test "branch drift (027, US2): a drifted chunk session is neither boundary-committed nor continued",
       %{root: root, feature: feature, worktree: worktree, pid: pid} do
    use_scenario(:branch_drift)

    {before_sha, 0} = System.cmd("git", ["rev-parse", "feature/001-fake"], cd: root)

    agent = ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree}))

    assert agent.state.last_outcome == :error

    assert {:failed,
            {:branch_drift, :implement, %{expected: "feature/001-fake", observed: "other"}}} =
             agent.state.terminal_reason

    # Neither branch moved: no boundary commit landed on the stray branch, and
    # the orchestrator's own branch is exactly where it started.
    {after_sha, 0} = System.cmd("git", ["rev-parse", "feature/001-fake"], cd: root)
    assert after_sha == before_sha

    {stray_sha, 0} = System.cmd("git", ["rev-parse", "other"], cd: root)
    assert stray_sha == before_sha

    {log, 0} = System.cmd("git", ["-C", root, "log", "--all", "--format=%s"])
    refute String.contains?(log, "implement task-phase")
  end

  test "missing dependency (063): the session's named dependency escalates and no further chunk starts",
       %{feature: feature, worktree: worktree, pid: pid} do
    use_scenario(:missing_dependency)

    agent = ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree}))

    assert agent.state.last_outcome == :error

    assert agent.state.terminal_reason ==
             {:escalated, {:needs_human, {:missing_dependencies, ["libpq-dev"]}}}

    # Exactly one session ran — never re-dispatched, never a second chunk.
    assert [prompt] = captured_prompts()
    assert prompt =~ "Phase 1: Setup"
  end

  test "missing dependency (067): a declared capability is annotated on the terminal reason",
       %{feature: feature, worktree: worktree, pid: pid} do
    Autonomous.DeclaredEnvFixture.declare(web: "1.65.2")
    use_scenario(:missing_capability)

    agent = ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree}))

    assert agent.state.terminal_reason ==
             {:escalated,
              {:needs_human,
               {:missing_dependencies, ["playwright"],
                [declared_capabilities: [{"playwright", :web}]]}}}

    assert [_one_session] = captured_prompts()
  end

  test "background (032, US1): a stranded session is re-dispatched once with the corrective note, then proceeds",
       %{root: root, feature: feature, worktree: worktree, pid: pid} do
    use_scenario(:background_once)

    agent = ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree}))

    prompts = captured_prompts()
    assert {agent.state.last_outcome, agent.state.terminal_reason} == {:ok, nil}

    # Phase 1 stranded, Phase 1 retried (same scope + note), then 2 and 3 as usual.
    assert Enum.at(prompts, 0) =~ ~s(Phase 1: Setup)
    refute Enum.at(prompts, 0) =~ "Retry note"
    assert Enum.at(prompts, 1) =~ ~s(Phase 1: Setup)
    assert Enum.at(prompts, 1) =~ "Retry note"
    assert Enum.at(prompts, 1) =~ "- npm run test:e2e"
    assert Enum.at(prompts, 2) =~ ~s(Phase 2: Core)
    # The flag reset on advance: phase 2 strands afresh, so it is retried too — never failed.
    assert Enum.at(prompts, 3) =~ ~s(Phase 2: Core)
    assert Enum.at(prompts, 3) =~ "Retry note"

    assert File.read!(Path.join(root, "specs/001-fake/tasks.md")) =~ "[X] T003"
  end

  test "background (032, US1): a second backgrounding on the same scope fails the feature, naming the command",
       %{feature: feature, worktree: worktree, pid: pid} do
    use_scenario(:background_always)

    agent = ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree}))

    assert agent.state.last_outcome == :error

    assert {:failed,
            {:backgrounded_command, %Autonomous.TaskPhaseRef{title: "Setup"},
             ["npm run test:e2e"]}} =
             agent.state.terminal_reason

    # exactly two sessions on phase 1; nothing dispatched past it
    assert [_, _] = captured_prompts()
  end

  # 071 (research R6): a chunk cut at its deadline is judged stuck by the same row 4 as
  # before, but the reason names the deadline and the command it was still running.
  test "deadline (071): a cut chunk lifts the deadline signal and fails naming the command",
       %{feature: feature, worktree: worktree, pid: pid} do
    FakeAcp.use(:running_call, command: "npx playwright test")

    for key <- [:phase_timeout, :implement_chunk_timeout_per_task] do
      prior = Application.fetch_env(:autonomous, key)
      Application.put_env(:autonomous, key, 1_500)

      on_exit(fn ->
        case prior do
          {:ok, v} -> Application.put_env(:autonomous, key, v)
          :error -> Application.delete_env(:autonomous, key)
        end
      end)
    end

    prior_limit = Application.fetch_env(:autonomous, :implement_no_progress_limit)
    Application.put_env(:autonomous, :implement_no_progress_limit, 1)

    on_exit(fn ->
      case prior_limit do
        {:ok, v} -> Application.put_env(:autonomous, :implement_no_progress_limit, v)
        :error -> Application.delete_env(:autonomous, :implement_no_progress_limit)
      end
    end)

    ExUnit.CaptureLog.capture_log(fn ->
      send(
        self(),
        {:agent, ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree}))}
      )
    end)

    assert_received {:agent, agent}

    assert {:failed, {:deadline_exceeded, %Autonomous.TaskPhaseRef{title: "Setup"}, d}} =
             agent.state.terminal_reason

    # The chunk's scaled deadline: `max(Chunking.deadline_ms/2, ctx.timeout)`.
    assert d.deadline_ms == 5_000
    assert d.no_progress == 1
    assert %{command: "npx playwright test", running_ms: ms} = d.running
    assert ms > 0
  end

  # 069 (issue #90): a drain stops the re-dispatch after an exhausted session. The
  # deadline cuts the stalled session; the drain latch is forced for the runner
  # process, as a real `Workers.drain/1` would set it while the session runs.
  test "drain (069): an exhausted chunk session is not re-dispatched, the step halts as superseded",
       %{feature: feature, worktree: worktree, pid: pid} do
    FakeAcp.use(:stall)

    for key <- [:phase_timeout, :implement_chunk_timeout_per_task] do
      prior = Application.fetch_env(:autonomous, key)
      Application.put_env(:autonomous, key, 1_500)

      on_exit(fn ->
        case prior do
          {:ok, v} -> Application.put_env(:autonomous, key, v)
          :error -> Application.delete_env(:autonomous, key)
        end
      end)
    end

    :ets.insert(Autonomous.Workers.DrainRequests, {self(), DateTime.utc_now()})
    on_exit(fn -> :ets.delete(Autonomous.Workers.DrainRequests, self()) end)

    ExUnit.CaptureLog.capture_log(fn ->
      send(
        self(),
        {:agent, ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree}))}
      )
    end)

    assert_received {:agent, agent}
    assert agent.state.terminal_reason == {:halted, :superseded}
    assert [_one_session] = captured_prompts()
  end

  # 069 (US3, research R5): a drain halt mid task-phase leaves no `implement_chunk`
  # checkpoint, so the next run resolves the first incomplete task-phase — the one
  # that was interrupted — and keeps the tasks already checked off.
  test "drain (069): a run resumed after a mid-task-phase drain restarts that task-phase",
       %{root: root, feature: feature, worktree: worktree, pid: pid} do
    tasks_path = Path.join(root, "specs/001-fake/tasks.md")
    File.write!(tasks_path, String.replace(File.read!(tasks_path), "- [ ] T001", "- [X] T001"))
    System.cmd("git", ["add", "-A"], cd: root)
    System.cmd("git", ["commit", "-m", "task 1 done"], cd: root)

    FakeAcp.use(:stall)

    for key <- [:phase_timeout, :implement_chunk_timeout_per_task] do
      prior = Application.fetch_env(:autonomous, key)
      Application.put_env(:autonomous, key, 1_500)

      on_exit(fn ->
        case prior do
          {:ok, v} -> Application.put_env(:autonomous, key, v)
          :error -> Application.delete_env(:autonomous, key)
        end
      end)
    end

    :ets.insert(Autonomous.Workers.DrainRequests, {self(), DateTime.utc_now()})

    ExUnit.CaptureLog.capture_log(fn ->
      send(
        self(),
        {:agent, ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree}))}
      )
    end)

    assert_received {:agent, halted}
    assert halted.state.terminal_reason == {:halted, :superseded}
    assert [first] = captured_prompts()
    assert first =~ "Phase 2: Core"

    # New run: drain cleared, healthy session.
    :ets.delete(Autonomous.Workers.DrainRequests, self())
    use_scenario(:default)

    resumed = ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree}))

    assert resumed.state.terminal_reason == nil
    assert [first_resumed | _] = captured_prompts()
    assert first_resumed =~ "Phase 2: Core"
    assert File.read!(tasks_path) =~ "[X] T001"
  end

  test "each chunk session is recorded in the store, without double-counting its cost",
       %{feature: feature, worktree: worktree, pid: pid} do
    # Regression for mod-player 003: a 7-chunk implement left NO trace in the
    # store until the whole step failed — the operator could not tell which
    # session went wrong. Now every dispatched chunk is its own
    # `:implement_chunk` phase_attempt (ordinal = run-wide sessions_used) with
    # its transcript, while the run's spend still comes from the roll-up
    # alone (the chunk rows write no cost_entry).
    repo_id = "o:chunk-runner-test-#{System.unique_integer([:positive])}"

    {:ok, run_id} =
      Autonomous.Store.Writer.open_run(repo_id, %{
        features: [
          %{
            feature_id: "001",
            slug: "fake",
            path: "specs/001-fake",
            number: 1,
            group: :backlog,
            created_at: nil
          }
        ],
        settings: %{},
        scope: :ad_hoc,
        layout: %{}
      })

    run_key = {repo_id, run_id}

    agent =
      ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree, run_key: run_key}))

    assert agent.state.last_outcome == :ok

    {:ok, detail} = Autonomous.Store.run(run_key)
    attempts = detail.features |> hd() |> Map.fetch!(:phase_attempts)
    chunks = Enum.filter(attempts, &(&1.phase == :implement_chunk))

    assert Enum.map(chunks, & &1.ordinal) == [1, 2, 3]

    assert Enum.map(chunks, & &1.label) == [
             "chunk 1/3 Setup",
             "chunk 2/3 Core",
             "chunk 3/3 Polish"
           ]

    assert Enum.all?(chunks, &(&1.outcome == :ok and &1.step == 6))

    assert %{scope: :task_phase, ordinal: 2, total: 3, number: "2", title: "Core", attempt: 1} =
             Enum.at(chunks, 1).substep

    assert {:ok, %{body: body}} =
             Autonomous.Store.transcript(Enum.at(chunks, 1).attempt_id)

    assert is_binary(body)

    # No per-chunk cost entries — the roll-up (recorded by FeatureRunner) is
    # the single row that feeds the run's spend.
    assert detail.cost_entries == []

    # The roll-up carries the step's actual summed cost (3 sessions x $0.10 in
    # this fake), so it is booked as :actual rather than the flat estimate.
    assert {cost, :actual} =
             Autonomous.Cost.for_phase(:implement, agent.state.last_result)

    assert_in_delta cost, 0.30, 0.001
  end

  test "039: large spend never halts between task-phases",
       %{feature: feature, worktree: worktree, pid: pid} do
    {:ok, ledger} =
      Ledger.start_link(name: :"ledger_test_#{System.unique_integer([:positive])}")

    Ledger.record(ledger, nil, 10_000.0)

    agent =
      ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree, ledger: ledger}))

    assert agent.state.terminal_reason == nil
    assert length(captured_prompts()) > 1
  end

  # The roll-up artifact gate used to anchor on the worktree's HEAD when the
  # invocation started. That is only the branch's fork point on a feature's
  # FIRST implement invocation; on a resume every earlier task-phase boundary
  # commit already sits below it, so the gate judged the feature on the resumed
  # slice alone. A slice that legitimately writes no code then failed a fully
  # implemented feature with `missing_artifact: "implementation changes"`,
  # while its implementation sat committed on the branch one commit down.
  test "a resumed invocation whose slice writes no code passes on the branch's already-committed implementation",
       %{feature: feature, worktree: worktree, pid: pid} do
    # First invocation: every task phase runs and commits real source files.
    agent = ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree}))
    assert agent.state.last_signals == %{}
    assert File.exists?(Path.join(worktree.path, "lib/fake_phase_3.ex"))

    # The branch carries the implementation as commits, not as a dirty tree.
    assert {"", 0} = System.cmd("git", ["status", "--porcelain"], cd: worktree.path)

    # Resume onto task-phase 3 with a session that only ticks tasks.md.
    use_scenario(:checkpoint_only)

    resumed =
      ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree, start_task_phase: 3}))

    assert resumed.state.last_outcome == :ok
    assert resumed.state.last_signals == %{}
  end

  test "with an unresolvable fork point the gate falls back to HEAD-at-start rather than failing",
       %{feature: feature, worktree: worktree, pid: pid} do
    # A branch `merge-base` cannot resolve against `pr_base` — the fallback
    # path. A first invocation still sees its own boundary commits.
    worktree = %{worktree | branch: "feature/999-never-created"}

    agent = ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree}))

    assert agent.state.last_outcome == :ok
    assert agent.state.last_signals == %{}
  end

  test "a terminal (non-transient) session error fails as :session_error" do
    %{feature: feature, worktree: worktree, pid: pid} = start_custom_repo(three_phase_tasks_md(1))

    use_scenario(:terminal_error)

    agent = ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree}))

    assert {:failed, {:session_error, _reason}} = agent.state.terminal_reason
    assert agent.state.last_outcome == :error
  end

  # T043 (feature 022, net one / US3): a stacked worktree carrying two
  # directories that share this feature's numeric prefix is FR-010's
  # ambiguous case — `SpecDir.file/3` must resolve `nil`, never settle on
  # either one. Silently adopting `specs/001-alpha`'s *already-complete* list
  # would make the chunk loop skip every task-phase and dispatch nothing; the
  # correct outcome is the FR-004 unstructured fallback, which dispatches the
  # whole (empty-on-disk) list as a single `:whole_list` session instead.
  test "an ambiguous spec dir falls back to the unstructured plan, never an inherited completed list",
       _ctx do
    root = Path.join(System.tmp_dir!(), "chunk_runner_#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    System.cmd("git", ["init"], cd: root)
    System.cmd("git", ["config", "user.email", "t@t"], cd: root)
    System.cmd("git", ["config", "user.name", "t"], cd: root)

    # Two directories sharing the "001-" numeric prefix, neither an exact
    # match for this feature's own slug ("orphan") — FR-010 ambiguity.
    alpha = Path.join(root, "specs/001-alpha")
    File.mkdir_p!(alpha)
    File.write!(Path.join(alpha, "tasks.md"), "# Tasks\n\n## Phase 1: Done\n\n- [X] T001 done\n")
    File.mkdir_p!(Path.join(root, "specs/001-beta"))

    System.cmd("git", ["add", "-A"], cd: root)
    System.cmd("git", ["commit", "-m", "seed"], cd: root)
    System.cmd("git", ["branch", "-M", "main"], cd: root)
    System.cmd("git", ["checkout", "-q", "-b", "feature/001-orphan"], cd: root)

    on_exit(fn -> File.rm_rf(root) end)

    feature = %Feature{id: "001", number: 1, slug: "orphan", path: "specs/001-orphan/spec.md"}
    worktree = %Worktree{path: root, branch: "feature/001-orphan", repo: root, feature_id: "001"}

    {:ok, pid} =
      AgentServer.start_link(
        agent: FeatureAgent,
        id: "chunkrunner-test-#{System.unique_integer([:positive])}",
        register_global: false
      )

    {:ok, _} =
      AgentServer.call(
        pid,
        Signal.new!("feature.init", %{
          feature: feature,
          worktree: worktree,
          ledger: nil,
          layout: nil,
          phase: :implement,
          resume_prompt: nil,
          remediation_prompt: nil,
          remediation_model: nil
        }),
        5_000
      )

    agent = ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree}))

    # One `:whole_list` session dispatched, not zero — proof the loop never
    # saw `specs/001-alpha/tasks.md` as its own, already-satisfied list.
    assert length(captured_prompts()) == 1
    assert agent.state.last_outcome == :ok
    assert agent.state.terminal_reason == nil
  end

  # 025 (contracts/implement-chunk-checkpoint-write.md §3): each successfully
  # completed task-phase writes a full `implement_chunk` checkpoint —
  # previously no producer ever set this column (research R4).
  test "each successful task-phase boundary writes a full implement_chunk checkpoint",
       %{feature: feature, worktree: worktree, pid: pid} do
    repo_id = "o:chunk-runner-checkpoint-#{System.unique_integer([:positive])}"

    {:ok, run_id} =
      Autonomous.Store.Writer.open_run(repo_id, %{
        features: [
          %{
            feature_id: "001",
            slug: "fake",
            path: "specs/001-fake",
            number: 1,
            group: :backlog,
            created_at: nil
          }
        ],
        settings: %{},
        scope: :ad_hoc,
        layout: %{}
      })

    run_key = {repo_id, run_id}

    agent =
      ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree, run_key: run_key}))

    assert agent.state.last_outcome == :ok

    # The final checkpoint reflects the last task-phase written (before
    # `FeatureRunner`'s own end-of-phase checkpoint would supersede it in the
    # real pipeline, which this direct `ChunkRunner.run/1` call never reaches).
    assert {:ok, checkpoint} = Autonomous.Store.checkpoint(run_key, "001")
    assert checkpoint.phase == :implement
    assert checkpoint.last_completed_phase == :analyze
    assert checkpoint.status == :in_progress

    ceiling =
      Autonomous.Config.implement_sessions_per_task_phase() * 3 +
        Autonomous.Config.implement_sessions_headroom()

    assert checkpoint.implement_chunk == %{
             ordinal: 3,
             number: "3",
             title: "Polish",
             total: 3,
             sessions_used: 3,
             ceiling: ceiling,
             scope: :task_phase
           }
  end

  # A `:sweep`/`:whole_list` boundary, or a non-`:ok` outcome, has no
  # task-phase identity to record — the checkpoint write is a no-op, leaving
  # whatever row already existed (`write_checkpoint/3`'s `nil` clause).
  test "a non-task-phase boundary writes no checkpoint (nil is a no-op, prior row intact)",
       %{feature: feature, worktree: worktree, pid: pid} do
    repo_id = "o:chunk-runner-checkpoint-noop-#{System.unique_integer([:positive])}"

    {:ok, run_id} =
      Autonomous.Store.Writer.open_run(repo_id, %{
        features: [
          %{
            feature_id: "001",
            slug: "fake",
            path: "specs/001-fake",
            number: 1,
            group: :backlog,
            created_at: nil
          }
        ],
        settings: %{},
        scope: :ad_hoc,
        layout: %{}
      })

    run_key = {repo_id, run_id}

    # Seed a prior checkpoint row directly — a `nil` write must leave it
    # untouched rather than clearing it.
    :ok =
      Autonomous.Store.Writer.record_checkpoint(run_key, "001", %{
        phase: :tasks,
        last_completed_phase: :plan,
        status: :in_progress
      })

    use_scenario(:terminal_error)

    agent =
      ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree, run_key: run_key}))

    assert {:failed, {:session_error, _reason}} = agent.state.terminal_reason

    assert {:ok, checkpoint} = Autonomous.Store.checkpoint(run_key, "001")
    assert checkpoint.phase == :tasks
    assert checkpoint.last_completed_phase == :plan
    assert checkpoint.implement_chunk == nil
  end

  # `analyze_remediation` must survive a mid-implement checkpoint write — it
  # is read back by `resume/2`'s context restore (contracts/
  # implement-chunk-checkpoint-write.md §3.1) — carried from the checkpoint
  # row `run/1` already loaded, never dropped by a chunk write.
  test "analyze_remediation survives a mid-implement chunk checkpoint write",
       %{feature: feature, worktree: worktree, pid: pid} do
    repo_id = "o:chunk-runner-checkpoint-remediation-#{System.unique_integer([:positive])}"

    {:ok, run_id} =
      Autonomous.Store.Writer.open_run(repo_id, %{
        features: [
          %{
            feature_id: "001",
            slug: "fake",
            path: "specs/001-fake",
            number: 1,
            group: :backlog,
            created_at: nil
          }
        ],
        settings: %{},
        scope: :ad_hoc,
        layout: %{}
      })

    run_key = {repo_id, run_id}

    :ok =
      Autonomous.Store.Writer.record_checkpoint(run_key, "001", %{
        phase: :implement,
        last_completed_phase: :analyze,
        status: :in_progress,
        analyze_remediation: %{attempts_used: 1, limit: 2}
      })

    agent =
      ChunkRunner.run(ctx(%{pid: pid, feature: feature, worktree: worktree, run_key: run_key}))

    assert agent.state.last_outcome == :ok

    assert {:ok, checkpoint} = Autonomous.Store.checkpoint(run_key, "001")
    assert checkpoint.analyze_remediation == %{attempts_used: 1, limit: 2}
  end

  @tag :integration
  test "LIVE: runs one real chunked implement session against a fixture target repo (paid, opt-in)",
       _ctx do
    repo =
      System.get_env("AUTONOMOUS_FIXTURE_REPO") ||
        flunk(
          "set AUTONOMOUS_FIXTURE_REPO to a repo path with a structured tasks.md ready for /speckit-implement"
        )

    # This test exercises the real agent, not the file's fake ACP agent — undo the
    # provider override for just this test.
    FakeAcp.reset()

    feature = %Feature{
      id: "001",
      number: 1,
      slug: "smoke",
      path: Path.join(repo, "specs/001-smoke/spec.md")
    }

    worktree = %Worktree{path: repo, branch: "main", repo: repo, feature_id: "001"}
    timeout = :timer.minutes(50)

    {:ok, pid} =
      AgentServer.start_link(
        agent: FeatureAgent,
        id: "chunkrunner-live-#{System.unique_integer([:positive])}",
        register_global: false
      )

    {:ok, _} =
      AgentServer.call(
        pid,
        Signal.new!("feature.init", %{
          feature: feature,
          worktree: worktree,
          ledger: nil,
          layout: nil,
          phase: :implement,
          resume_prompt: nil,
          remediation_prompt: nil,
          remediation_model: nil
        }),
        timeout
      )

    agent =
      ChunkRunner.run(%{
        pid: pid,
        feature: feature,
        worktree: worktree,
        layout: nil,
        timeout: timeout,
        step: 6,
        ledger: nil
      })

    assert agent.state.last_outcome in [:ok, :error]
    assert agent.state.history != []
  end
end
