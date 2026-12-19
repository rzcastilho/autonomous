defmodule Autonomous.Web.EscalationsLiveTest do
  # Starts the real named Coordinator and mutates transcript_root/worktree_root
  # app env — must not run concurrently with another test claiming that name.
  # StoreCase (018) clears every store table before each test, so an earlier
  # test's (in this file or another) in-flight run never leaks into this
  # file's checkpoint/escalation assertions.
  use Autonomous.StoreCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Autonomous.{Config, Coordinator, Feature, Layout, RepoIdentity, RunContext}
  alias Autonomous.NeedsHuman.Question

  @endpoint Autonomous.Web.Endpoint

  setup do
    prior = %{
      transcript_root: Application.get_env(:autonomous, :transcript_root),
      worktree_root: Application.get_env(:autonomous, :worktree_root),
      console_test_runner: Application.get_env(:autonomous, :console_test_runner)
    }

    root = Path.join(System.tmp_dir!(), "esc_cp_#{System.unique_integer([:positive])}")
    wt_root = Path.join(System.tmp_dir!(), "esc_wt_#{System.unique_integer([:positive])}")

    Application.put_env(:autonomous, :transcript_root, root)
    Application.put_env(:autonomous, :worktree_root, wt_root)

    on_exit(fn ->
      File.rm_rf(root)
      File.rm_rf(wt_root)

      Enum.each(prior, fn
        {k, nil} -> Application.delete_env(:autonomous, k)
        {k, v} -> Application.put_env(:autonomous, k, v)
      end)

      if pid = Process.whereis(Coordinator), do: GenServer.stop(pid)
    end)

    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end

  defp feat(id, slug),
    do: %Feature{
      id: id,
      number: System.unique_integer([:positive, :monotonic]),
      slug: slug,
      path: "#{id}.md"
    }

  # 018: `resume/2` and `EscalationsLive` both read the target's checkpoint
  # and the run's state from the store — every fixture below seeds a
  # store-backed run via `seed_store_checkpoint/4` (or `seed_store_run/1` for
  # several features at once).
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
      outcome: :error,
      model: "sonnet",
      cost_usd: 0.0,
      cost_kind: :estimate,
      session_id: "s1",
      error: nil
    }
  end

  # One store run carrying every entry's feature + checkpoint, so a test
  # exercising several diverted features at once (the Escalations list) sees
  # them all from a single `run_detail/1` read — three separate `open_run/2`
  # calls would each supersede the last, leaving only the final feature's
  # checkpoint visible (018, FR-034).
  defp seed_store_run(entries) do
    repo_id = RepoIdentity.partition(Config.repo())
    {:ok, segment} = RepoIdentity.resolve(Config.repo())
    {:ok, layout} = Layout.build(Config.repo(), segment, :ad_hoc)

    features =
      Enum.map(entries, fn {feature, _phase, _status, _opts} ->
        %{
          feature_id: feature.id,
          slug: feature.slug,
          path: feature.path,
          number: feature.number,
          group: feature.group,
          created_at: feature.created_at,
          workflow: feature.workflow
        }
      end)

    settings =
      entries
      |> List.first()
      |> elem(3)
      |> Keyword.get(
        :run_context,
        %RunContext{}
      )
      |> RunContext.to_map()

    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features: features,
        settings: settings,
        scope: :ad_hoc,
        layout: layout
      })

    run_key = {repo_id, run_id}

    Enum.each(entries, fn {feature, phase, status, opts} ->
      reason = Keyword.get(opts, :reason, "test fixture")

      :ok =
        Writer.record_phase_attempt(run_key, %{
          attempt: minimal_attempt(feature.id, phase),
          checkpoint: %{
            phase: phase,
            last_completed_phase: phase,
            status: status,
            reason: reason,
            session_id: Keyword.get(opts, :session_id, "s1"),
            implement_chunk: Keyword.get(opts, :implement_chunk),
            analyze_remediation: Keyword.get(opts, :analyze_remediation)
          }
        })

      :ok = Writer.record_feature_terminal(run_key, feature.id, status, reason, [])
    end)

    run_key
  end

  defp seed_store_checkpoint(feature, phase, status, opts \\ []) do
    seed_store_run([{feature, phase, status, opts}])
  end

  # `outcomes` maps feature id -> {status, reason}; any feature without an
  # entry just releases and stays :running (no-op runner, same trick
  # mission_control_live_test.exs uses).
  defp start_coordinator(features, outcomes) do
    runner = fn feature, notify ->
      case Map.fetch(outcomes, feature.id) do
        {:ok, {status, reason}} -> notify.(feature.id, status, reason)
        :error -> :ok
      end
    end

    {:ok, pid} =
      Coordinator.start_link(name: Coordinator, features: features, runner: runner, owner: self())

    pid
  end

  # Regression: divert reasons are arbitrary terms, and the artifact gate
  # produces a 3-tuple. Rendering it raw raised Protocol.UndefinedError
  # (Phoenix.HTML.Safe is only implemented for `{:safe, iodata}` tuples), so
  # the whole page 500'd instead of showing the escalation.
  test "renders a tuple divert reason instead of crashing the page", %{conn: conn} do
    reason = {:missing_artifact, :implement, "implementation changes"}
    seed_store_run([{feat("e20", "slug-e20"), :implement, :failed, reason: reason}])

    pid = start_coordinator([feat("e20", "slug-e20")], %{"e20" => {:failed, reason}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ ~s(data-escalation="e20")
    assert html =~ "missing_artifact"
    assert html =~ "implementation changes"
  end

  test "the hand-built %Feature{} carries and renders spec_number", %{conn: conn} do
    reason = "needs human"

    run_key =
      seed_store_run([{feat("e21", "slug-e21"), :clarify, :escalated, reason: reason}])

    :ok = Writer.record_spec_number(run_key, "e21", 15)

    pid = start_coordinator([feat("e21", "slug-e21")], %{"e21" => {:escalated, reason}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ ~s(data-escalation="e21")
    assert html =~ "spec 015"
  end

  test "renders not allocated when the feature's spec_number is nil", %{conn: conn} do
    reason = "needs human"
    seed_store_run([{feat("e22", "slug-e22"), :clarify, :escalated, reason: reason}])

    pid = start_coordinator([feat("e22", "slug-e22")], %{"e22" => {:escalated, reason}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ ~s(data-escalation="e22")
    assert html =~ "spec not allocated"
  end

  # Regression (019): the escalation that leaves nothing in flight *parks* its
  # own run, and `Autonomous.current_run_id/0` only ever finds an
  # `:in_flight` one. Sourcing this page's `run_detail/1` from it alone meant
  # the run resolved to `nil` the moment it parked, so a perfectly good
  # checkpoint rendered as "No usable checkpoint" and the guided `resume/2`
  # form was withheld exactly when the operator needed it — leaving full
  # restart as the only console recovery path (FR-023).
  test "offers resume from the checkpoint after the escalation parked the run", %{conn: conn} do
    run_key =
      seed_store_run([
        {feat("021", "slug-021"), :clarify, :escalated,
         reason: "needs human", session_id: "sess-21"}
      ])

    :ok =
      Writer.park_run(run_key, %{stopped_by: "021", status: :escalated, reason: "needs human"})

    pid = start_coordinator([feat("021", "slug-021")], %{"021" => {:escalated, "needs human"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ ~s(data-escalation="021")
    assert html =~ ~s(data-checkpoint="ok")
    refute html =~ ~s(data-checkpoint="absent")
    assert html =~ ~s(id="resume-form-021")
    assert html =~ "sess-21"
  end

  # Regression (019), the recovery half of the same blind spot: the page's
  # *display* resolves the run parked-first, but its resume handler called
  # `Autonomous.resume/2` raw — and that reads the run through
  # `Store.current_run_key/1`, which only ever finds an `:in_flight` one. So
  # every resume from a genuinely parked run (i.e. every real escalation)
  # failed `:no_manifest` while the form sat there fully populated.
  # `continue_run/1` is the parked-run door and takes the same options.
  test "resume from a parked run continues it instead of failing :no_manifest", %{conn: conn} do
    run_key =
      seed_store_run([
        {feat("022", "slug-022"), :clarify, :escalated,
         reason: "needs human", session_id: "sess-22"}
      ])

    :ok =
      Writer.park_run(run_key, %{stopped_by: "022", status: :escalated, reason: "needs human"})

    pid = start_coordinator([feat("022", "slug-022")], %{"022" => {:escalated, "needs human"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    Application.put_env(:autonomous, :console_test_runner, fn _feature, _notify ->
      :ok
    end)

    {:ok, view, _html} = live(conn, "/escalations")

    html =
      render_submit(view, "resume", %{
        "feature_id" => "022",
        "prompt" => "the palette collapses during drag",
        "from" => "clarify"
      })

    assert html =~ "Feature 022 resumed"
    refute html =~ "no_manifest"
    assert {:ok, %{run: %{state: :in_flight}}} = Store.run(run_key)
  end

  # `continue_run/1` always resumes the run's own `stopped_by`, so a parked
  # run recovers through the feature that parked it. Silently applying this
  # operator's guidance to a different feature would be worse than refusing.
  test "resume targeting a feature other than the one that parked the run refuses loudly", %{
    conn: conn
  } do
    run_key =
      seed_store_run([
        {feat("023", "slug-023"), :clarify, :escalated, reason: "needs human"},
        {feat("024", "slug-024"), :analyze, :halted, reason: "critical finding"}
      ])

    :ok =
      Writer.park_run(run_key, %{stopped_by: "023", status: :escalated, reason: "needs human"})

    pid =
      start_coordinator([feat("023", "slug-023"), feat("024", "slug-024")], %{})

    Coordinator.notify(pid, "023", :escalated, "needs human")
    Coordinator.notify(pid, "024", :halted, "critical finding")
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    {:ok, view, _html} = live(conn, "/escalations")

    html =
      render_submit(view, "resume", %{
        "feature_id" => "024",
        "prompt" => "",
        "from" => "analyze"
      })

    assert html =~ "the run is parked at 023"
    assert {:ok, %{run: %{state: :parked}}} = Store.run(run_key)
  end

  # 035 US3: the resume form for the stopping feature goes through
  # `continue_run/1`, so a refusal there leaves the run parked and shows why.
  test "a refused resume from a parked run leaves it parked with the same stopper and shows the cause",
       %{conn: conn} do
    run_key =
      seed_store_run([
        {feat("025", "slug-025"), :analyze, :halted, reason: "critical finding"}
      ])

    :ok =
      Writer.park_run(run_key, %{stopped_by: "025", status: :halted, reason: "critical finding"})

    pid = start_coordinator([feat("025", "slug-025")], %{"025" => {:halted, "critical finding"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    {:ok, view, _html} = live(conn, "/escalations")
    before = Store.run(run_key)

    for params <- [
          %{"prompt" => "", "remediation_model" => "nope"},
          %{"prompt" => "try again", "remediation_model" => "nope"}
        ] do
      html =
        render_submit(
          view,
          "resume",
          Map.merge(%{"feature_id" => "025", "from" => "analyze"}, params)
        )

      assert html =~ "Resume failed: unknown model"
      assert html =~ "nope"
    end

    assert Store.run(run_key) == before

    assert {:ok, %{run: %{state: :parked, stopped_by: "025", stopped_reason: "critical finding"}}} =
             Store.run(run_key)
  end

  # The restart half: with a parked run `resolve/1` refuses
  # `:decision_required` without an explicit decision, and the fresh `run/1`
  # that follows would be refused too (a parked run is never superseded
  # automatically). A full restart is the operator closing the stopped chain
  # out and starting over, so the page decides `:end`.
  test "full restart from a parked run ends it, then starts a fresh run", %{conn: conn} do
    run_key =
      seed_store_run([{feat("107", "slug-107"), :clarify, :escalated, reason: "needs human"}])

    :ok =
      Writer.park_run(run_key, %{stopped_by: "107", status: :escalated, reason: "needs human"})

    pid = start_coordinator([feat("107", "slug-107")], %{"107" => {:escalated, "needs human"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    Application.put_env(:autonomous, :console_test_runner, fn _feature, _notify ->
      :ok
    end)

    {:ok, view, _html} = live(conn, "/escalations")

    html = render_click(view, "full_restart", %{"id" => "107"})

    assert html =~ "restarted from phase 1"
    refute html =~ "decision_required"

    assert {:ok, %{run: %{state: :completed, outcome: :ended_by_operator}}} =
             Store.run(run_key)
  end

  test "lists every diverted feature with divert reason + checkpoint pointer", %{conn: conn} do
    seed_store_run([
      {feat("e1", "slug-e1"), :clarify, :escalated, reason: "needs human", session_id: "sess-1"},
      {feat("e2", "slug-e2"), :analyze, :halted,
       reason: "critical finding", session_id: "sess-2"},
      {feat("e3", "slug-e3"), :implement, :failed, reason: :timeout}
    ])

    # 019: one feature releases at a time, and the first divert (Release.next/3
    # rule 2) stops the whole chain — e2/e3 would never actually be released
    # by the runner at all, let alone diverted, if this went through the
    # normal outcome-map dispatch `start_coordinator/2` uses. Forcing all
    # three statuses directly via `Coordinator.notify/4` (a raw, outside-actor
    # update — the same mechanism `web/reconcile_test.exs` exercises) is the
    # only way left to reach "three simultaneously diverted features," and
    # this test only cares that the Escalations page renders every diverted
    # entry in `per_feature`, not how each one got there.
    pid =
      start_coordinator(
        [feat("e1", "slug-e1"), feat("e2", "slug-e2"), feat("e3", "slug-e3")],
        %{}
      )

    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    Coordinator.notify(pid, "e1", :escalated, "needs human")
    Coordinator.notify(pid, "e2", :halted, "critical finding")
    Coordinator.notify(pid, "e3", :failed, :timeout)
    :sys.get_state(pid)

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ ~s(data-escalation="e1")
    assert html =~ "needs human"
    assert html =~ "clarify"
    assert html =~ "sess-1"

    assert html =~ ~s(data-escalation="e2")
    assert html =~ "critical finding"
    assert html =~ "analyze"
    assert html =~ "sess-2"

    assert html =~ ~s(data-escalation="e3")
    assert html =~ "implement"
  end

  test "escalated feature shows clarify questions/options and the recorded run context", %{
    conn: conn
  } do
    # `specs/<id>-<slug>` — the directory PhaseRequest pins
    # SPECIFY_FEATURE_DIRECTORY to, and the only one SpecDir will accept as this
    # feature's. A name unrelated to the feature's id was only ever found because
    # the old scan globbed `specs/**/spec.md` across every feature in the tree.
    spec_dir =
      [
        Application.fetch_env!(:autonomous, :worktree_root),
        "e4-slug-e4",
        "specs",
        "e4-slug-e4"
      ]
      |> Path.join()

    File.mkdir_p!(spec_dir)

    File.write!(Path.join(spec_dir, "spec.md"), """
    # Spec

    ## NEEDS HUMAN

    Which database backend should feature 004 use?

    - SQLite
    - Postgres

    ## Next Section

    unrelated content
    """)

    ctx = %RunContext{
      plan_stack: [],
      pr_base: "main",
      pr_remote: "origin"
    }

    seed_store_checkpoint(feat("e4", "slug-e4"), :clarify, :escalated,
      reason: "needs human",
      session_id: "sess-4",
      run_context: ctx
    )

    pid = start_coordinator([feat("e4", "slug-e4")], %{"e4" => {:escalated, "needs human"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ "Which database backend should feature 004 use?"
    assert html =~ "SQLite"
    assert html =~ "Postgres"
    refute html =~ "unrelated content"

    assert html =~ "pr_base"
    assert html =~ "pr_base=<span>main</span>"
    refute html =~ "&quot;main&quot;"
  end

  test "guidance + start-phase override submit calls resume/2 and clears the escalation on success",
       %{conn: conn} do
    seed_store_checkpoint(feat("e5", "slug-e5"), :clarify, :escalated)
    pid = start_coordinator([feat("e5", "slug-e5")], %{"e5" => {:escalated, "needs human"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    Application.put_env(:autonomous, :console_test_runner, fn _feature, _notify ->
      :ok
    end)

    {:ok, view, html} = live(conn, "/escalations")
    assert html =~ ~s(data-escalation="e5")
    assert html =~ ~s(data-form="resume")
    assert html =~ ~s(data-field="remediation-prompt")
    assert html =~ ~s(data-field="remediation-model")
    assert html =~ "Default (clarify"

    html =
      render_submit(view, "resume", %{
        "feature_id" => "e5",
        "prompt" => "try again",
        "from" => "plan"
      })

    assert html =~ "Feature e5 resumed"
    refute html =~ ~s(data-escalation="e5")
    assert Process.whereis(Coordinator)
  end

  test "remediation prompt + model submit alongside guidance calls resume/2 and clears the escalation",
       %{conn: conn} do
    seed_store_checkpoint(feat("e9", "slug-e9"), :analyze, :halted)
    pid = start_coordinator([feat("e9", "slug-e9")], %{"e9" => {:halted, "critical finding"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    Application.put_env(:autonomous, :console_test_runner, fn _feature, _notify ->
      :ok
    end)

    {:ok, view, html} = live(conn, "/escalations")
    assert html =~ ~s(data-escalation="e9")

    html =
      render_submit(view, "resume", %{
        "feature_id" => "e9",
        "prompt" => "",
        "from" => "analyze",
        "remediation_prompt" => "Fix the money-type Critical.",
        "remediation_model" => "opus"
      })

    assert html =~ "Feature e9 resumed"
    refute html =~ ~s(data-escalation="e9")
    assert Process.whereis(Coordinator)
  end

  test "full-restart action calls resolve/2 then run/1, restarting from phase 1 and freeing the worktree",
       %{conn: conn} do
    # 019: a feature with no store record at all falls back to
    # `EscalationsLive`'s own `identity_number/2`, which derives
    # `Feature.number` from the id via `String.to_integer/1` (real feature
    # ids are always numeric strings — `Backlog`/`SingleSpec.next_id/1`) —
    # this test's id must be numeric to exercise that fallback honestly.
    pid = start_coordinator([feat("106", "slug-e6")], %{"106" => {:halted, "budget"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    Application.put_env(:autonomous, :console_test_runner, fn _feature, _notify ->
      :ok
    end)

    {:ok, view, html} = live(conn, "/escalations")
    assert html =~ ~s(data-escalation="106")

    html = render_click(view, "full_restart", %{"id" => "106"})

    assert html =~ "restarted from phase 1"
    assert html =~ "worktree freed"
    refute html =~ ~s(data-escalation="106")
    assert Process.whereis(Coordinator)
  end

  test "missing checkpoint steers to full restart only, no resume option offered", %{conn: conn} do
    # 019: see the numeric-id note above — this id also has no store record.
    pid = start_coordinator([feat("107", "slug-e7")], %{"107" => {:halted, "boom"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ ~s(data-escalation="107")
    assert html =~ "No usable checkpoint — full restart only."
    refute html =~ ~s(data-form="resume")
    assert html =~ ~s(data-action="full-restart-107")
  end

  # ---- 016 T038: resume panel states whole-run continuation + active-run refusal (S7) ----

  test "resume panel copy states that resuming continues the whole run, not only the selected feature",
       %{conn: conn} do
    seed_store_checkpoint(feat("e14", "slug-e14"), :clarify, :escalated,
      reason: "needs human",
      session_id: "sess-14"
    )

    pid = start_coordinator([feat("e14", "slug-e14")], %{"e14" => {:escalated, "needs human"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ ~s(data-resume-scope-note)
    assert html =~ "Resuming continues the whole run"
  end

  # 019: under the sequential one-at-a-time Release policy, a feature that
  # escalates always drains in-flight to empty with nothing else releasable
  # (Release.next/3 rule 2 — "stop" is checked before "release" — fires
  # regardless of any other feature's position), so the Coordinator finishes
  # (parks) the instant an escalation exists. There is no longer a reachable
  # state where an escalation card is on-screen *and* `guard_active_run/1`
  # still sees an unfinished run — the two were only simultaneously true
  # under the old prereq-blocked-dependent model (a `blocker` stuck forever
  # `:blocked` on `e15`), which 019 retired outright. The guard itself is
  # unchanged and still covered directly against the facade in
  # `resume_test.exs` ("a live unfinished Coordinator refuses resume/2
  # without :force") and `resume_run_test.exs` — this file only asserts what
  # the Escalations page itself can still produce: a resume from an already
  # open (i.e., already-parked) escalation always succeeds, never hits the
  # active-run refusal. See the "clears the escalation on success" tests
  # above for that coverage.
  test "an escalation card only ever exists once its run has parked, so its own resume is never active-run-refused",
       %{conn: conn} do
    seed_store_checkpoint(feat("e15", "slug-e15"), :clarify, :escalated, reason: "needs human")
    pid = start_coordinator([feat("e15", "slug-e15")], %{"e15" => {:escalated, "needs human"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    assert Coordinator.status(pid).finished?

    Application.put_env(:autonomous, :console_test_runner, fn _feature, _notify ->
      :ok
    end)

    {:ok, view, html} = live(conn, "/escalations")
    assert html =~ ~s(data-escalation="e15")

    html =
      render_submit(view, "resume", %{
        "feature_id" => "e15",
        "prompt" => "",
        "from" => "clarify"
      })

    assert html =~ "Feature e15 resumed"
    refute html =~ "a run is already live for this repository"
  end

  test "empty escalation set renders the all-clear empty state", %{conn: conn} do
    refute Process.whereis(Coordinator)

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ ~s(data-state="all-clear")
    assert html =~ ~s(class="empty-state-title")
  end

  # ---- task-phase picker (US2, checkpoint-implement-chunk.md §4) ----------

  defp write_tasks_md(id, slug, content) do
    spec_dir =
      [
        Application.fetch_env!(:autonomous, :worktree_root),
        "#{id}-#{slug}",
        "specs",
        "#{id}-#{slug}"
      ]
      |> Path.join()

    File.mkdir_p!(spec_dir)
    File.write!(Path.join(spec_dir, "tasks.md"), content)
  end

  test "task-phase picker rendered for a structured implement checkpoint, defaulting to the recorded position",
       %{conn: conn} do
    write_tasks_md("e10", "slug-e10", """
    # Tasks

    ## Phase 1: Setup

    - [X] T001 first thing

    ## Phase 2: Core

    - [ ] T002 second thing

    ## Phase 3: Polish

    - [ ] T003 third thing
    """)

    seed_store_checkpoint(feat("e10", "slug-e10"), :implement, :failed,
      reason: "stuck",
      session_id: "sess-10",
      implement_chunk: %{
        ordinal: 2,
        number: "2",
        title: "Core",
        total: 3,
        sessions_used: 1,
        ceiling: 10,
        scope: :task_phase
      }
    )

    pid = start_coordinator([feat("e10", "slug-e10")], %{"e10" => {:failed, "stuck"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ ~s(data-field="task-phase")
    # Ordinals render zero-padded (docs/design-constitution.md ordinal rule).
    assert html =~ "01/03 · 1: Setup ✓"
    assert html =~ "02/03 · 2: Core"
    assert html =~ "03/03 · 3: Polish"
    assert html =~ ~r/<option value="2"[^>]*selected/
    refute html =~ "data-weak-match"
  end

  test "task-phase picker absent when the recorded task list is unstructured", %{conn: conn} do
    seed_store_checkpoint(feat("e11", "slug-e11"), :implement, :failed, reason: "stuck")

    pid = start_coordinator([feat("e11", "slug-e11")], %{"e11" => {:failed, "stuck"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ ~s(data-escalation="e11")
    refute html =~ ~s(data-field="task-phase")
  end

  test "task-phase picker absent when the checkpoint's last_phase isn't implement", %{conn: conn} do
    write_tasks_md("e12", "slug-e12", """
    # Tasks

    ## Phase 1: Setup

    - [ ] T001 first thing
    """)

    seed_store_checkpoint(feat("e12", "slug-e12"), :analyze, :halted, reason: "critical finding")

    pid = start_coordinator([feat("e12", "slug-e12")], %{"e12" => {:halted, "critical finding"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ ~s(data-escalation="e12")
    refute html =~ ~s(data-field="task-phase")
  end

  test "submitted task-phase ordinal is accepted by the resume form and resume/2 still succeeds",
       %{conn: conn} do
    write_tasks_md("e13", "slug-e13", """
    # Tasks

    ## Phase 1: Setup

    - [X] T001 first thing

    ## Phase 2: Core

    - [ ] T002 second thing
    """)

    seed_store_checkpoint(feat("e13", "slug-e13"), :implement, :failed,
      implement_chunk: %{
        ordinal: 2,
        number: "2",
        title: "Core",
        total: 2,
        sessions_used: 1,
        ceiling: 8,
        scope: :task_phase
      }
    )

    pid = start_coordinator([feat("e13", "slug-e13")], %{"e13" => {:failed, "stuck"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    Application.put_env(:autonomous, :console_test_runner, fn _feature, _notify ->
      :ok
    end)

    {:ok, view, html} = live(conn, "/escalations")
    assert html =~ ~s(data-escalation="e13")

    html =
      render_submit(view, "resume", %{
        "feature_id" => "e13",
        "prompt" => "",
        "from" => "implement",
        "from_task_phase" => "2"
      })

    assert html =~ "Feature e13 resumed"
    refute html =~ ~s(data-escalation="e13")
  end

  # ---- auto-remediation attempt history (017, SC-005) ------------------------

  test "renders the exhausted-attempts summary above the resume controls", %{conn: conn} do
    seed_store_checkpoint(feat("e14", "slug-e14"), :analyze, :escalated,
      reason: "{:high_findings, :auto_remediation_exhausted}",
      session_id: "sess-14",
      analyze_remediation: %{attempts_used: 2, limit: 2, threshold: "high", enabled: true}
    )

    pid = start_coordinator([feat("e14", "slug-e14")], %{"e14" => {:escalated, "exhausted"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ ~s(data-auto-remediation)
    assert html =~ "auto-remediation: 2/2 attempts exhausted (threshold high)"
  end

  test "a partial attempt budget reads as spent, not exhausted", %{conn: conn} do
    seed_store_checkpoint(feat("e15", "slug-e15"), :analyze, :failed,
      reason: "{:failed, :remediation_failed}",
      session_id: "sess-15",
      analyze_remediation: %{attempts_used: 1, limit: 4, threshold: "critical", enabled: true}
    )

    pid =
      start_coordinator([feat("e15", "slug-e15")], %{"e15" => {:failed, "remediation failed"}})

    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ "auto-remediation: 1/4 attempts spent (threshold critical)"
  end

  test "a pre-017 checkpoint renders no auto-remediation line at all", %{conn: conn} do
    seed_store_checkpoint(feat("e16", "slug-e16"), :analyze, :halted, reason: "critical finding")

    pid = start_coordinator([feat("e16", "slug-e16")], %{"e16" => {:halted, "critical finding"}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ ~s(data-escalation="e16")
    refute html =~ ~s(data-auto-remediation)
  end

  # ---- awaiting answers panel (029 US3) --------------------------------------

  defp open_awaiting_run(feature_id, round_info) do
    repo_id = RepoIdentity.partition(Config.repo())

    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features: [
          %{
            feature_id: feature_id,
            slug: "slug-#{feature_id}",
            path: "#{feature_id}.md",
            number: String.to_integer(feature_id),
            group: :backlog,
            created_at: nil
          }
        ],
        settings: %{},
        scope: :ad_hoc,
        layout: %{}
      })

    run_key = {repo_id, run_id}
    {:ok, seq} = Writer.record_feature_awaiting(run_key, feature_id, round_info)
    {run_key, seq}
  end

  test "numbered questions render one field per Qn with context, options and recommended", %{
    conn: conn
  } do
    questions = [
      %Question{
        id: "Q1",
        text: "Prorate mid-month changes?",
        context: "Decides ledger split behavior.",
        options: ["A) Prorate by day", "B) Apply from next period"],
        recommended: "B — simplest statement"
      },
      %Question{id: "Q2", text: "Which timezone?", context: nil, options: [], recommended: "UTC"}
    ]

    open_awaiting_run("501", %{
      round: 1,
      max_rounds: 3,
      questions_raw: "## NEEDS HUMAN\n\n### Q1: Prorate mid-month changes?\n",
      questions: {:numbered, questions},
      answer_timeout_s: 1_800
    })

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ ~s(data-question="Q1")
    assert html =~ "Prorate mid-month changes?"
    assert html =~ "Decides ledger split behavior."
    assert html =~ "A) Prorate by day"
    assert html =~ "B) Apply from next period"
    assert html =~ "B — simplest statement"
    assert html =~ ~s(data-question="Q2")
    assert html =~ ~s(name="answers[Q1]")
    assert html =~ ~s(name="answers[Q2]")
    refute html =~ ~s(name="answers[*]")
  end

  test "Use recommended fills the matching field", %{conn: conn} do
    questions = [
      %Question{id: "Q1", text: "Prorate?", context: nil, options: [], recommended: "yes"}
    ]

    open_awaiting_run("502", %{
      round: 1,
      max_rounds: 3,
      questions_raw: "## NEEDS HUMAN\n\n### Q1: Prorate?\n",
      questions: {:numbered, questions},
      answer_timeout_s: 1_800
    })

    {:ok, view, _html} = live(conn, "/escalations")

    html =
      render_click(view, "use_default", %{"feature_id" => "502", "qid" => "Q1", "text" => "yes"})

    assert html =~ ~s(name="answers[Q1]")
    assert html =~ ">yes</textarea>"
  end

  test "an unstructured block still renders a single freeform field", %{conn: conn} do
    open_awaiting_run("503", %{
      round: 1,
      max_rounds: 3,
      questions_raw: "## NEEDS HUMAN\n\nWhich database backend?",
      questions: {:freeform, "Which database backend?"},
      answer_timeout_s: 1_800
    })

    {:ok, _view, html} = live(conn, "/escalations")

    assert html =~ "Which database backend?"
    assert html =~ ~s(name="answers[*]")
    refute html =~ ~s(data-question="Q1")
  end

  # ---- 067: the declared-capability annotation ------------------------------

  @annotated {:needs_human,
              {:missing_dependencies, ["playwright"],
               [declared_capabilities: [{"playwright", :web}]]}}

  defp escalations_html(conn, id, reason) do
    seed_store_run([{feat(id, "slug-#{id}"), :implement, :escalated, reason: reason}])
    pid = start_coordinator([feat(id, "slug-#{id}")], %{id => {:escalated, reason}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    live(conn, "/escalations")
  end

  defp text(view, selector), do: view |> element(selector) |> render()

  test "067: an annotated reason reads as names only, with the capability on its own line", %{
    conn: conn
  } do
    {:ok, view, html} = escalations_html(conn, "e67", @annotated)

    reason = text(view, "[data-divert-reason]")
    assert reason =~ "needs human — missing dependencies: playwright"
    refute reason =~ "declared"

    line = text(view, "[data-declared-capabilities]")
    assert line =~ "playwright → image.capabilities.web"
    assert line =~ "declared in this image"

    refute html =~ "declared_capabilities"
    refute html =~ "{:needs_human"
    assert length(String.split(html, "image.capabilities.")) == 2
  end

  test "067: the saved annotation is not recomputed from the declared environment", %{conn: conn} do
    {:ok, view, _} = escalations_html(conn, "e68", @annotated)
    before = text(view, "[data-declared-capabilities]")

    Autonomous.DeclaredEnvFixture.declare([])
    {:ok, view, _} = live(conn, "/escalations")

    assert text(view, "[data-declared-capabilities]") == before
  end

  test "067: an unannotated missing-dependency reason renders as before", %{conn: conn} do
    reason = {:needs_human, {:missing_dependencies, ["libpq-dev"]}}
    {:ok, view, html} = escalations_html(conn, "e69", reason)

    refute has_element?(view, "[data-declared-capabilities]")

    expected =
      reason
      |> Autonomous.Web.RunSettingsView.format_value()
      |> Phoenix.HTML.html_escape()
      |> Phoenix.HTML.safe_to_string()

    assert html =~ "reason: " <> expected
  end

  # ---- 070: bug fixes ------------------------------------------------------

  defp bug(id), do: %{feat(id, "slug-#{id}") | workflow: :bugfix, group: :ad_hoc}

  defp bugfix_card(conn, id, phase, status, reason) do
    seed_store_run([{bug(id), phase, status, reason: reason}])
    pid = start_coordinator([bug(id)], %{id => {status, reason}})
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    live(conn, "/escalations")
  end

  defp resume_options(view, id) do
    html = view |> element(~s(#resume-form-#{id} select[name="from"])) |> render()

    for [_, value] <- Regex.scan(~r/<option value="([a-z_]+)"/, html), do: value
  end

  for {name, id, phase, status, reason, words} <- [
        {"an invalid report", "b01", :assess, :escalated,
         {:bugfix_invalid, "documented\nbehaviour"},
         "bug report assessed invalid: documented behaviour"},
        {"open questions", "b02", :assess, :escalated,
         {:needs_human, {:bugfix_questions, ["which provider?", "tokens too?"]}},
         "needs human — open questions in the assessment: which provider?; tokens too?"},
        {"a partial fix", "b03", :fix, :escalated, {:bugfix_fix_status, :partial},
         "fix reported partial"},
        {"exhausted attempts", "b04", :test, :escalated,
         {:bugfix_exhausted, 2, {:test, :failed, ["Reproduction (post-fix)"]}},
         "no fix held after 2 attempts; last: test result failed " <>
           "(unconfirmed: Reproduction (post-fix))"},
        {"a scope breach", "b05", :review, :failed, {:bugfix_scope, :review, ["lib/a.ex"]},
         "review changed files outside the bug report: lib/a.ex"},
        {"a refused revert", "b06", :test, :failed,
         {:bugfix_revert_failed, "git commit exited 1"},
         "could not revert the failed attempt: git commit exited 1"}
      ] do
    @tag :us2
    test "070: #{name} reads in plain words", %{conn: conn} do
      {id, reason} = {unquote(id), unquote(Macro.escape(reason))}
      {:ok, view, html} = bugfix_card(conn, id, unquote(phase), unquote(status), reason)

      assert text(view, "[data-divert-reason]") =~ unquote(words)
      refute html =~ "{:bugfix"
      refute html =~ "bugfix_"
    end
  end

  describe "071: deadline end reason" do
    @cut_reason {:deadline_exceeded, :test,
                 %{
                   deadline_ms: 3_000_000,
                   running: %{name: "Bash", command: "npx playwright test", running_ms: 2_400_000}
                 }}

    test "a bug fix cut at its deadline reads in plain words", %{conn: conn} do
      {:ok, view, html} = bugfix_card(conn, "d01", :test, :failed, @cut_reason)

      assert text(view, "[data-divert-reason]") =~
               "test deadline exceeded after 50 min " <>
                 "(last command still running for 40 min: npx playwright test)"

      refute html =~ "{:deadline_exceeded"
    end

    test "a pre-071 failure keeps its old text", %{conn: conn} do
      {:ok, view, _html} = bugfix_card(conn, "d02", :test, :failed, {:test, :error})

      refute text(view, "[data-divert-reason]") =~ "deadline exceeded after"
    end
  end

  @tag :us2
  test "070: a bug fix resumes from its own phases, defaulting to the checkpoint", %{conn: conn} do
    {:ok, view, _} = bugfix_card(conn, "b10", :fix, :escalated, {:bugfix_fix_status, :partial})

    assert resume_options(view, "b10") == ~w(assess review fix test)

    assert view
           |> element(~s(#resume-form-b10 option[selected]))
           |> render() =~ ~s(value="fix")
  end

  test "070: a bug fix's full restart says it starts from assess", %{conn: conn} do
    {:ok, view, _} = bugfix_card(conn, "b11", :fix, :escalated, {:bugfix_fix_status, :partial})
    html = render(view)

    assert html =~ "restarts from assess"
    refute html =~ "restarts from specify"
    assert html =~ "a bug fix: from assess"
  end

  @tag :us2
  test "070: a spec-driven feature keeps the spec-driven phases", %{conn: conn} do
    {:ok, view, _} = escalations_html(conn, "s10", "test fixture")

    assert resume_options(view, "s10") ==
             ~w(specify clarify plan tasks analyze implement converge)

    assert render(view) =~ "restarts from specify"
    refute render(view) =~ "a bug fix: from assess"
  end
end
