defmodule Autonomous.ChunkingTest do
  use ExUnit.Case, async: true

  alias Autonomous.{ChunkState, Chunking, Config, TaskPhaseRef, TaskPlan}
  alias Autonomous.TaskPlan.{Task, TaskPhase}

  # ---- fixtures --------------------------------------------------------------

  defp make_task(id, complete?),
    do: %Task{id: id, text: "task #{id}", complete?: complete?, line: 1}

  defp make_task_phase(ordinal, task_count, complete? \\ false) do
    tasks = for n <- 1..task_count, do: make_task("T#{ordinal}0#{n}", complete?)

    %TaskPhase{
      ordinal: ordinal,
      number: to_string(ordinal),
      title: "Phase #{ordinal}",
      tasks: tasks
    }
  end

  defp make_plan(task_phases, structured? \\ true),
    do: %TaskPlan{task_phases: task_phases, structured?: structured?, source: nil}

  defp complete_task_phase(plan, ordinal) do
    task_phases =
      Enum.map(plan.task_phases, fn
        %{ordinal: ^ordinal} = tp -> %{tp | tasks: Enum.map(tp.tasks, &%{&1 | complete?: true})}
        tp -> tp
      end)

    %{plan | task_phases: task_phases}
  end

  defp five_phase_plan, do: make_plan(for(n <- 1..5, do: make_task_phase(n, 1)))

  # ---- test driver ------------------------------------------------------------
  #
  # Repeatedly calls Chunking.next/2, using `react_fun.(scope, state)` to decide
  # the signals to fold for each dispatched scope, until a terminal decision
  # ({:done,_} / {:halted,_,_} / {:failed,_,_}) is reached. Returns
  # {terminal_decision, dispatched_scopes_in_order}.

  defp run(state, react_fun, signals \\ %{}, scopes \\ []) do
    case Chunking.next(state, signals) do
      {:dispatch, scope, state1} ->
        run(state1, react_fun, react_fun.(scope, state1), [scope | scopes])

      {:skip, _tp, state1} ->
        run(state1, react_fun, %{}, scopes)

      terminal ->
        {terminal, Enum.reverse(scopes)}
    end
  end

  # Folds `implement_no_progress_limit - 1` no-progress exhaustion signals —
  # each one still redispatches the same scope, leaving the state one fold away
  # from row 4. The limit is read from `Config` rather than hardcoded so these
  # tests describe the rule instead of the current default.
  defp fold_no_progress_to_brink(state) do
    Enum.map_reduce(1..(Config.implement_no_progress_limit() - 1)//1, state, fn _i, acc ->
      {:dispatch, scope, next} = Chunking.next(acc, %{outcome: :exhausted, progress?: false})
      {scope, next}
    end)
  end

  defp succeed_fun(scope, state) do
    case scope do
      {:task_phase, tp} -> %{outcome: :ok, plan: complete_task_phase(state.plan, tp.ordinal)}
      {:sweep, tasks} -> %{outcome: :ok, plan: complete_ids(state.plan, Enum.map(tasks, & &1.id))}
      :whole_list -> %{outcome: :ok, plan: state.plan}
    end
  end

  defp complete_ids(plan, ids) do
    task_phases =
      Enum.map(plan.task_phases, fn tp ->
        %{
          tp
          | tasks: Enum.map(tp.tasks, &if(&1.id in ids, do: %{&1 | complete?: true}, else: &1))
        }
      end)

    %{plan | task_phases: task_phases}
  end

  # ---- start/2: frozen ceiling -----------------------------------------------

  describe "start/2" do
    test "freezes ceiling = per_task_phase * task_phase_count + headroom" do
      state = Chunking.start(five_phase_plan())
      assert state.ceiling == 2 * 5 + 4
      assert state.cursor == 1
      assert state.sessions_used == 0
    end

    test "uses max(task_phase_count, 1) for an unstructured (zero-task-phase) plan" do
      state = Chunking.start(make_plan([], false))
      assert state.ceiling == 2 * 1 + 4
    end

    test "accepts :from_ordinal and :sessions_used for resume" do
      state = Chunking.start(five_phase_plan(), from_ordinal: 3, sessions_used: 7)
      assert state.cursor == 3
      assert state.sessions_used == 7
    end
  end

  # ---- rows 1/2 — session errors ----------------------------------------------

  describe "row 1 — transient error retries the same scope" do
    test "redispatches the same task-phase, no no_progress change" do
      state = Chunking.start(five_phase_plan())
      {:dispatch, {:task_phase, tp1}, state1} = Chunking.next(state, %{})

      assert {:dispatch, {:task_phase, ^tp1}, state2} =
               Chunking.next(state1, %{outcome: :error, transient?: true})

      assert state2.attempt == 2
      assert state2.sessions_used == 2
      assert state2.no_progress == 0
    end
  end

  describe "row 2 — a non-transient error fails the feature" do
    test "carries the error reason" do
      state = Chunking.start(five_phase_plan())
      {:dispatch, _scope, state1} = Chunking.next(state, %{})

      assert Chunking.next(state1, %{outcome: :error, transient?: false, error: "boom"}) ==
               {:failed, {:session_error, "boom"}, state1}
    end
  end

  describe "row 0 — branch drift (027, US2)" do
    test "drift fails immediately, ahead of every other signal" do
      state = Chunking.start(five_phase_plan())
      {:dispatch, _scope, state1} = Chunking.next(state, %{})
      d = %{expected: "feature/001-s", observed: "other"}

      assert Chunking.next(state1, %{outcome: :ok, branch_drift: d}) ==
               {:failed, {:branch_drift, :implement, d}, state1}
    end

    test "drift wins even alongside a transient error, progress, and a drain request" do
      state = Chunking.start(five_phase_plan())
      {:dispatch, _scope, state1} = Chunking.next(state, %{})
      d = %{expected: "feature/001-s", observed: {:detached, "abc1234"}}

      assert Chunking.next(state1, %{
               outcome: :error,
               transient?: true,
               progress?: true,
               drain?: true,
               branch_drift: d
             }) == {:failed, {:branch_drift, :implement, d}, state1}
    end
  end

  describe "row B — backgrounded command (032, US1)" do
    defp dispatched_first do
      state = Chunking.start(five_phase_plan())
      {:dispatch, {:task_phase, tp1}, state1} = Chunking.next(state, %{})
      {tp1, state1}
    end

    test "first backgrounding re-dispatches the same scope with the flag set" do
      {tp1, state1} = dispatched_first()
      refute state1.background_retried?

      assert {:dispatch, {:task_phase, ^tp1}, state2} =
               Chunking.next(state1, %{outcome: :ok, backgrounded: ["mix test"]})

      assert state2.background_retried?
      assert state2.attempt == state1.attempt + 1
      assert state2.sessions_used == state1.sessions_used + 1
      assert state2.cursor == state1.cursor
    end

    test "a second backgrounding fails with the command and the scope's ref" do
      {tp1, state1} = dispatched_first()

      {:dispatch, _scope, state2} =
        Chunking.next(state1, %{outcome: :ok, backgrounded: ["mix test"]})

      assert {:failed, {:backgrounded_command, %TaskPhaseRef{} = ref, ["mix test"]}, _} =
               Chunking.next(state2, %{outcome: :ok, backgrounded: ["mix test"]})

      assert ref.ordinal == tp1.ordinal
    end

    test "ceiling reached fails as :session_ceiling, not as a retry" do
      state = %ChunkState{Chunking.start(five_phase_plan()) | ceiling: 1}
      {:dispatch, _scope, state1} = Chunking.next(state, %{})

      assert {:failed, {:session_ceiling, 1}, _} =
               Chunking.next(state1, %{outcome: :ok, backgrounded: ["mix test"]})
    end

    test "ahead of outcome rows: an :exhausted or :ok session with progress still retries" do
      {tp1, state1} = dispatched_first()

      for outcome <- [:ok, :exhausted] do
        assert {:dispatch, {:task_phase, ^tp1}, %{background_retried?: true}} =
                 Chunking.next(state1, %{outcome: outcome, progress?: true, backgrounded: ["x"]})
      end
    end

    test "the flag resets when the cursor advances" do
      {tp1, state1} = dispatched_first()
      {:dispatch, _scope, state2} = Chunking.next(state1, %{outcome: :ok, backgrounded: ["x"]})
      assert state2.background_retried?

      plan_after = complete_task_phase(five_phase_plan(), tp1.ordinal)

      assert {:dispatch, {:task_phase, tp2}, state3} =
               Chunking.next(state2, %{outcome: :ok, plan: plan_after})

      assert tp2.ordinal == tp1.ordinal + 1
      refute state3.background_retried?
    end

    test "the flag resets when the sweep starts" do
      plan = make_plan([make_task_phase(1, 2)])
      state = Chunking.start(plan)
      {:dispatch, {:task_phase, _}, state1} = Chunking.next(state, %{})
      {:dispatch, _, state2} = Chunking.next(state1, %{outcome: :ok, backgrounded: ["x"]})
      assert state2.background_retried?

      # phase finished, one task still unchecked → sweep dispatched fresh
      leftover = %{
        plan
        | task_phases: [
            %{hd(plan.task_phases) | tasks: [make_task("T101", true), make_task("T102", false)]}
          ]
      }

      assert {:dispatch, {:sweep, _}, state3} =
               Chunking.next(state2, %{outcome: :ok, plan: leftover})

      refute state3.background_retried?
    end

    test "an empty backgrounded list is ignored" do
      {_tp1, state1} = dispatched_first()

      assert {:dispatch, _, %{background_retried?: false}} =
               Chunking.next(state1, %{outcome: :error, transient?: true, backgrounded: []})
    end

    test "failure_sentence/1 names the task-phase and the command" do
      ref = %TaskPhaseRef{ordinal: 2, number: "2", title: "Core"}
      s = Chunking.failure_sentence({:backgrounded_command, ref, ["npm run e2e", "other"]})
      assert s =~ ~s(task-phase 2 "Core")
      assert s =~ "npm run e2e"
    end
  end

  # ---- rows 3-5 — exhaustion ----------------------------------------------------

  describe "rows 3/5 — exhaustion continuation" do
    test "progress resets no_progress and continues" do
      state = Chunking.start(five_phase_plan())
      {:dispatch, {:task_phase, tp1}, state1} = Chunking.next(state, %{})
      state1 = %{state1 | no_progress: 1}

      assert {:dispatch, {:task_phase, ^tp1}, state2} =
               Chunking.next(state1, %{outcome: :exhausted, progress?: true})

      assert state2.no_progress == 0
      assert state2.attempt == 2
    end

    test "no progress increments no_progress but a single attempt never fails" do
      state = Chunking.start(five_phase_plan())
      {:dispatch, {:task_phase, tp1}, state1} = Chunking.next(state, %{})

      assert {:dispatch, {:task_phase, ^tp1}, state2} =
               Chunking.next(state1, %{outcome: :exhausted, progress?: false})

      assert state2.no_progress == 1
    end

    test "reaching the no-progress limit fails as stuck_task_phase" do
      limit = Config.implement_no_progress_limit()
      state = Chunking.start(five_phase_plan())
      {:dispatch, {:task_phase, tp1}, state1} = Chunking.next(state, %{})

      {scopes, brink} = fold_no_progress_to_brink(state1)
      assert Enum.all?(scopes, &match?({:task_phase, ^tp1}, &1))

      assert {:failed, {:stuck_task_phase, ref, ^limit}, _state} =
               Chunking.next(brink, %{outcome: :exhausted, progress?: false})

      assert ref == %TaskPhaseRef{ordinal: 1, number: "1", title: "Phase 1"}
    end

    test "alternating progress/no-progress never reaches the no-progress bound" do
      state = Chunking.start(five_phase_plan())
      {:dispatch, {:task_phase, tp1}, state1} = Chunking.next(state, %{})

      final =
        Enum.reduce(1..10, state1, fn i, acc ->
          progress? = rem(i, 2) == 0

          {:dispatch, {:task_phase, ^tp1}, next_state} =
            Chunking.next(acc, %{outcome: :exhausted, progress?: progress?})

          next_state
        end)

      assert final.no_progress in [0, 1]
    end
  end

  # ---- row 6 — session ceiling -------------------------------------------------

  describe "row 6 — session ceiling" do
    test "a steadily progressing task-phase is not killed before the ceiling" do
      state = %ChunkState{Chunking.start(five_phase_plan()) | ceiling: 20}
      {:dispatch, {:task_phase, tp1}, state1} = Chunking.next(state, %{})

      final =
        Enum.reduce(1..10, state1, fn _i, acc ->
          {:dispatch, {:task_phase, ^tp1}, next_state} =
            Chunking.next(acc, %{outcome: :exhausted, progress?: true})

          next_state
        end)

      # initial dispatch (1) + 10 continuations = 11, comfortably under 20
      assert final.sessions_used == 11
    end

    test "ceiling reached mid-task-phase fails distinctly from stuck" do
      state = %ChunkState{Chunking.start(five_phase_plan()) | ceiling: 3}
      {:dispatch, {:task_phase, _tp1}, state1} = Chunking.next(state, %{})
      assert state1.sessions_used == 1

      {:dispatch, _scope, state2} = Chunking.next(state1, %{outcome: :exhausted, progress?: true})
      assert state2.sessions_used == 2

      {:dispatch, _scope, state3} = Chunking.next(state2, %{outcome: :exhausted, progress?: true})
      assert state3.sessions_used == 3

      # sessions_used is now == ceiling — the fold that would otherwise
      # continue must fail as :session_ceiling instead, distinct from a
      # no-progress {:stuck_task_phase, ...}.
      assert {:failed, {:session_ceiling, 3}, _state4} =
               Chunking.next(state3, %{outcome: :exhausted, progress?: true})
    end

    test "ceiling reached at a boundary (fresh dispatch decision) fails without continuing" do
      state = %ChunkState{Chunking.start(five_phase_plan()) | ceiling: 1}
      {:dispatch, {:task_phase, tp1}, state1} = Chunking.next(state, %{})
      assert state1.sessions_used == 1

      plan_after = complete_task_phase(five_phase_plan(), tp1.ordinal)

      assert {:failed, {:session_ceiling, 1}, _state2} =
               Chunking.next(state1, %{outcome: :ok, plan: plan_after})
    end
  end

  # ---- row 4 — stuck task-phase identity for non-task-phase scopes -------------

  describe "row 4 — stuck ref identity for sweep/fallback scopes" do
    test "no-progress during the sweep fails with a sweep TaskPhaseRef" do
      limit = Config.implement_no_progress_limit()
      plan = make_plan([make_task_phase(1, 1, false)])
      state = Chunking.start(plan)

      {:dispatch, {:task_phase, _tp1}, s1} = Chunking.next(state, %{})

      {:dispatch, {:sweep, _tasks}, s2} = Chunking.next(s1, %{outcome: :ok, plan: plan})

      {scopes, brink} = fold_no_progress_to_brink(s2)
      assert Enum.all?(scopes, &match?({:sweep, _tasks}, &1))

      assert {:failed, {:stuck_task_phase, ref, ^limit}, _s} =
               Chunking.next(brink, %{outcome: :exhausted, progress?: false})

      assert ref == %TaskPhaseRef{ordinal: 2, number: "sweep", title: "final sweep"}
    end

    test "no-progress during the unstructured fallback fails with a whole_list TaskPhaseRef" do
      limit = Config.implement_no_progress_limit()
      plan = make_plan([], false)
      state = Chunking.start(plan)

      {:dispatch, :whole_list, s1} = Chunking.next(state, %{})

      {scopes, brink} = fold_no_progress_to_brink(s1)
      assert Enum.all?(scopes, &(&1 == :whole_list))

      assert {:failed, {:stuck_task_phase, ref, ^limit}, _s} =
               Chunking.next(brink, %{outcome: :exhausted, progress?: false})

      assert ref == %TaskPhaseRef{ordinal: 1, number: nil, title: "tasks.md"}
    end
  end

  # ---- next/1 — default empty signals -------------------------------------------

  describe "next/1" do
    test "defaults signals to an empty map, identical to next/2 with %{}" do
      state = Chunking.start(five_phase_plan())

      assert Chunking.next(state) == Chunking.next(state, %{})
    end
  end

  # ---- row 13 — unchecked task without an id names by line/text ----------------

  describe "row 13 — unchecked task naming" do
    test "a task without an id is named by line and text" do
      task_no_id = %Task{id: nil, text: "some free text here", complete?: false, line: 42}
      tp = %TaskPhase{ordinal: 1, number: "1", title: "Phase 1", tasks: [task_no_id]}
      plan = make_plan([tp])
      state = Chunking.start(plan)

      {:dispatch, {:task_phase, _tp1}, s1} = Chunking.next(state, %{})
      {:dispatch, {:sweep, _tasks}, s2} = Chunking.next(s1, %{outcome: :ok, plan: plan})

      assert {:failed, {:unchecked_tasks, [name]}, _s3} =
               Chunking.next(s2, %{outcome: :ok, plan: plan})

      assert name == "line 42: some free text here"
    end
  end

  # ---- row 7 (026) — drain requested (supersession) ------------------------

  describe "row 7 — drain requested (026)" do
    test "an absent drain? signal leaves today's rows unchanged" do
      state = Chunking.start(five_phase_plan())
      {:dispatch, {:task_phase, tp1}, state1} = Chunking.next(state, %{})
      plan = complete_task_phase(state1.plan, tp1.ordinal)

      assert {:dispatch, {:task_phase, _tp2}, _state2} =
               Chunking.next(state1, %{outcome: :ok, plan: plan})
    end

    test "halts at a boundary (a scope's session just succeeded)" do
      state = Chunking.start(five_phase_plan())
      {:dispatch, {:task_phase, tp1}, state1} = Chunking.next(state, %{})
      plan = complete_task_phase(state1.plan, tp1.ordinal)

      assert Chunking.next(state1, %{outcome: :ok, plan: plan, drain?: true}) ==
               {:halted, :superseded,
                %{state1 | plan: plan, cursor: 2, attempt: 1, no_progress: 0}}
    end

    # 069: a drain stops every re-dispatch, not only the one after a success.
    defp scope_states do
      {:dispatch, _scope, tp_state} = Chunking.next(Chunking.start(five_phase_plan()), %{})

      {:dispatch, :whole_list, wl_state} =
        Chunking.next(Chunking.start(make_plan([], false)), %{})

      [
        task_phase: tp_state,
        sweep: %{tp_state | swept?: true},
        whole_list: wl_state
      ]
    end

    @drain_halts [
      {"exhausted with progress", %{outcome: :exhausted, progress?: true}, 0},
      {"exhausted without progress below the limit", %{outcome: :exhausted, progress?: false}, 1},
      {"transient error", %{outcome: :error, transient?: true}, 0},
      {"first backgrounding", %{outcome: :ok, backgrounded: ["mix test"]}, 0},
      {"first backgrounding after exhaustion", %{outcome: :exhausted, backgrounded: ["x"]}, 0}
    ]

    for {name, signals, no_progress} <- @drain_halts do
      test "halts instead of re-dispatching: #{name}" do
        for {kind, state1} <- scope_states() do
          signals = Map.put(unquote(Macro.escape(signals)), :drain?, true)

          assert {:halted, :superseded, halted} = Chunking.next(state1, signals),
                 "scope #{kind}"

          assert halted.sessions_used == state1.sessions_used
          assert halted.attempt == state1.attempt
          assert halted.no_progress == unquote(no_progress)
          refute halted.background_retried?
        end
      end
    end

    test "a drain-halted fold does not consume a session even when retried later" do
      [{_, state1} | _] = scope_states()

      assert {:halted, :superseded, halted} =
               Chunking.next(state1, %{outcome: :exhausted, progress?: true, drain?: true})

      assert halted.sessions_used == 1
    end
  end

  # ---- 069 US2 — a real failure outranks the drain ---------------------------

  describe "failures win over a pending drain (069)" do
    defp first_state do
      {:dispatch, _scope, state1} = Chunking.next(Chunking.start(five_phase_plan()), %{})
      state1
    end

    test "branch drift" do
      state1 = first_state()
      d = %{expected: "a", observed: "b"}

      assert {:failed, {:branch_drift, :implement, ^d}, _} =
               Chunking.next(state1, %{
                 outcome: :exhausted,
                 progress?: true,
                 drain?: true,
                 branch_drift: d
               })
    end

    test "session death" do
      state1 = first_state()
      died = %{kind: :ended_early, excerpt: "x"}

      assert {:failed, {:session_died, %TaskPhaseRef{}, ^died}, _} =
               Chunking.next(state1, %{outcome: :error, session_died: died, drain?: true})
    end

    test "missing dependency" do
      state1 = first_state()

      assert {:escalated, {:needs_human, {:missing_dependencies, ["libpq-dev"]}}, _} =
               Chunking.next(state1, %{
                 outcome: :ok,
                 missing_dependencies: ["libpq-dev"],
                 drain?: true
               })
    end

    test "second backgrounding" do
      state1 = first_state()
      state2 = %{state1 | background_retried?: true}

      assert {:failed, {:backgrounded_command, %TaskPhaseRef{}, ["mix test"]}, _} =
               Chunking.next(state2, %{outcome: :ok, backgrounded: ["mix test"], drain?: true})
    end

    test "non-transient session error" do
      state1 = first_state()

      assert {:failed, {:session_error, "boom"}, _} =
               Chunking.next(state1, %{outcome: :error, error: "boom", drain?: true})
    end

    test "no-progress limit reached" do
      {_scopes, brink} = fold_no_progress_to_brink(first_state())
      limit = Config.implement_no_progress_limit()

      assert {:failed, {:stuck_task_phase, %TaskPhaseRef{}, ^limit}, _} =
               Chunking.next(brink, %{outcome: :exhausted, progress?: false, drain?: true})
    end

    test "ceiling reached on a continuation" do
      state1 = %{first_state() | ceiling: 1}
      ceiling = state1.ceiling

      assert {:failed, {:session_ceiling, ^ceiling}, _} =
               Chunking.next(state1, %{outcome: :exhausted, progress?: true, drain?: true})
    end

    test "ceiling reached on a background retry" do
      state1 = %{first_state() | ceiling: 1}

      assert {:failed, {:session_ceiling, 1}, _} =
               Chunking.next(state1, %{outcome: :ok, backgrounded: ["mix test"], drain?: true})
    end
  end

  describe "no-drain parity (069, FR-003)" do
    test "drain?: false equals the key absent and never halts" do
      {_scopes, brink} = fold_no_progress_to_brink(first_state())

      states =
        Keyword.values(scope_states()) ++
          [
            %{first_state() | ceiling: 1},
            %{first_state() | background_retried?: true},
            brink
          ]

      for state <- states,
          outcome <- [nil, :ok, :exhausted, :error],
          progress? <- [true, false],
          transient? <- [true, false],
          backgrounded <- [nil, ["mix test"]] do
        base = %{outcome: outcome, progress?: progress?, transient?: transient?}
        base = if backgrounded, do: Map.put(base, :backgrounded, backgrounded), else: base

        absent = Chunking.next(state, base)
        explicit = Chunking.next(state, Map.put(base, :drain?, false))

        assert explicit == absent
        refute match?({:halted, _, _}, explicit), inspect(base)
      end
    end
  end

  # ---- row 8 — unstructured fallback --------------------------------------------

  describe "row 8 — FR-004 unstructured fallback" do
    test "dispatches :whole_list once, then a second time on exhaustion+progress" do
      plan = make_plan([], false)
      state = Chunking.start(plan)

      assert {:dispatch, :whole_list, state1} = Chunking.next(state, %{})
      assert state1.sessions_used == 1

      assert {:dispatch, :whole_list, state2} =
               Chunking.next(state1, %{outcome: :exhausted, progress?: true})

      assert state2.sessions_used == 2
    end

    test "a successful whole_list session reaches :done" do
      plan = make_plan([], false)
      state = Chunking.start(plan)
      {:dispatch, :whole_list, state1} = Chunking.next(state, %{})

      assert {:done, _state2} = Chunking.next(state1, %{outcome: :ok, plan: plan})
    end
  end

  # ---- rows 9-11 — skip / dispatch / done ---------------------------------------

  describe "rows 9-11 — skip, dispatch, done" do
    test "5 task-phases complete in one attempt each ⇒ exactly 5 dispatches then :done" do
      state = Chunking.start(five_phase_plan())
      {terminal, scopes} = run(state, &succeed_fun/2)

      assert length(scopes) == 5
      assert Enum.map(scopes, fn {:task_phase, tp} -> tp.ordinal end) == [1, 2, 3, 4, 5]
      assert match?({:done, _}, terminal)
    end

    test "task-phases 1-2 pre-complete ⇒ 2 skips, dispatch starts at 3" do
      plan =
        make_plan([
          make_task_phase(1, 1, true),
          make_task_phase(2, 1, true),
          make_task_phase(3, 1, false)
        ])

      state = Chunking.start(plan)

      assert {:skip, tp1, state1} = Chunking.next(state, %{})
      assert tp1.ordinal == 1

      assert {:skip, tp2, state2} = Chunking.next(state1, %{})
      assert tp2.ordinal == 2

      assert {:dispatch, {:task_phase, tp3}, _state3} = Chunking.next(state2, %{})
      assert tp3.ordinal == 3
    end

    test "an out-of-scope completion (phase 5 finished by phase 3's session) is later skipped" do
      plan = make_plan(for(n <- 1..5, do: make_task_phase(n, 1)))
      state = Chunking.start(plan, from_ordinal: 3)

      {:dispatch, {:task_phase, tp3}, state1} = Chunking.next(state, %{})
      assert tp3.ordinal == 3

      # phase 3's session also completes phase 5's task, out of scope
      plan_after = plan |> complete_task_phase(3) |> complete_task_phase(5)

      assert {:dispatch, {:task_phase, tp4}, state2} =
               Chunking.next(state1, %{outcome: :ok, plan: plan_after})

      assert tp4.ordinal == 4

      plan_after2 = complete_task_phase(plan_after, 4)

      assert {:skip, tp5, _state3} = Chunking.next(state2, %{outcome: :ok, plan: plan_after2})
      assert tp5.ordinal == 5
    end
  end

  # ---- SC-002 — failure-reason vocabulary is exhaustive and each maps to a
  # distinct sentence -----------------------------------------------------------

  describe "failure_sentence/1 (SC-002)" do
    @tag :sc002
    test "each of the four reasons maps to a distinct, on-topic sentence" do
      ref = %TaskPhaseRef{ordinal: 3, number: "3", title: "Polish"}

      sentences = %{
        stuck_task_phase: Chunking.failure_sentence({:stuck_task_phase, ref, 2}),
        session_ceiling: Chunking.failure_sentence({:session_ceiling, 10}),
        unchecked_tasks: Chunking.failure_sentence({:unchecked_tasks, ["T007", "T012"]}),
        session_error: Chunking.failure_sentence({:session_error, "boom"})
      }

      assert sentences.stuck_task_phase ==
               ~s(task-phase 3 "Polish" made no progress in 2 consecutive sessions)

      assert sentences.session_ceiling ==
               "feature exhausted its implement session budget (10 sessions)"

      assert sentences.unchecked_tasks == "tasks still unchecked after the sweep: T007, T012"
      assert sentences.session_error == ~s(implement session failed: "boom")

      # exhaustive by construction: four reasons, four distinct sentences.
      assert sentences |> Map.values() |> Enum.uniq() |> length() == 4
    end

    @tag :sc002
    test "every terminal {:failed, reason} the decision table can produce has a sentence" do
      # Drive each of the four failure paths through next/2 itself (not just
      # by hand-building the reason tuple) so this stays honest to what the
      # decision table actually emits.
      stuck_state = Chunking.start(five_phase_plan())
      {:dispatch, {:task_phase, _tp1}, s1} = Chunking.next(stuck_state, %{})
      {_scopes, s2} = fold_no_progress_to_brink(s1)

      assert {:failed, stuck_reason, _} =
               Chunking.next(s2, %{outcome: :exhausted, progress?: false})

      ceiling_state = %ChunkState{Chunking.start(five_phase_plan()) | ceiling: 1}
      {:dispatch, _scope, c1} = Chunking.next(ceiling_state, %{})

      assert {:failed, ceiling_reason, _} =
               Chunking.next(c1, %{outcome: :exhausted, progress?: true})

      sweep_plan = make_plan([make_task_phase(1, 1, false)])
      sweep_state = Chunking.start(sweep_plan)
      {:dispatch, {:task_phase, _tp}, sw1} = Chunking.next(sweep_state, %{})
      {:dispatch, {:sweep, _}, sw2} = Chunking.next(sw1, %{outcome: :ok, plan: sweep_plan})

      assert {:failed, unchecked_reason, _} =
               Chunking.next(sw2, %{outcome: :ok, plan: sweep_plan})

      error_state = Chunking.start(five_phase_plan())
      {:dispatch, _scope, e1} = Chunking.next(error_state, %{})

      assert {:failed, error_reason, _} =
               Chunking.next(e1, %{outcome: :error, transient?: false, error: "boom"})

      sentences =
        [stuck_reason, ceiling_reason, unchecked_reason, error_reason]
        |> Enum.map(&Chunking.failure_sentence/1)

      assert Enum.all?(sentences, &is_binary/1)
      assert sentences |> Enum.uniq() |> length() == 4
    end
  end

  # ---- rows 12-13 — sweep --------------------------------------------------------

  describe "rows 12-13 — sweep" do
    test "leftover tasks after every task-phase dispatched trigger one sweep" do
      # The one task-phase's own session returns :ok without checking off its
      # task — the leftover is picked up by the sweep, not by re-dispatching
      # the task-phase.
      plan = make_plan([make_task_phase(1, 1, false)])
      state = Chunking.start(plan)

      {:dispatch, {:task_phase, tp1}, state1} = Chunking.next(state, %{})
      assert tp1.ordinal == 1

      assert {:dispatch, {:sweep, tasks}, state2} =
               Chunking.next(state1, %{outcome: :ok, plan: plan})

      assert Enum.map(tasks, & &1.id) == ["T101"]
      assert state2.swept?

      assert {:done, _state3} =
               Chunking.next(state2, %{outcome: :ok, plan: complete_ids(plan, ["T101"])})
    end

    test "sweep exhaustion continues without ever dispatching a second sweep" do
      plan = make_plan([make_task_phase(1, 2, false)])
      state = Chunking.start(plan)

      {:dispatch, {:task_phase, _tp1}, state1} = Chunking.next(state, %{})

      assert {:dispatch, {:sweep, tasks}, state2} =
               Chunking.next(state1, %{outcome: :ok, plan: plan})

      assert length(tasks) == 2
      assert state2.swept?

      # sweep exhausts having completed one of the two
      plan_partial = complete_ids(plan, ["T101"])

      assert {:dispatch, {:sweep, remaining}, state3} =
               Chunking.next(state2, %{outcome: :exhausted, progress?: true, plan: plan_partial})

      assert Enum.map(remaining, & &1.id) == ["T102"]
      assert state3.swept?
    end

    test "unchecked tasks surviving the sweep fail the step by name" do
      plan = make_plan([make_task_phase(1, 2, false)])
      state = Chunking.start(plan)

      {:dispatch, {:task_phase, _tp1}, state1} = Chunking.next(state, %{})
      {:dispatch, {:sweep, _tasks}, state2} = Chunking.next(state1, %{outcome: :ok, plan: plan})

      # sweep completes only one of the two, then finishes (:ok)
      plan_partial = complete_ids(plan, ["T101"])

      assert Chunking.next(state2, %{outcome: :ok, plan: plan_partial}) ==
               {:failed, {:unchecked_tasks, ["T102"]}, %{state2 | plan: plan_partial}}
    end
  end

  describe "deadline_ms/2" do
    test "a small scope gets the flat phase-timeout floor" do
      plan = make_plan([make_task_phase(1, 1)])
      {:task_phase, tp} = {:task_phase, hd(plan.task_phases)}

      assert Chunking.deadline_ms({:task_phase, tp}, plan) == Config.phase_timeout()
    end

    test "a dense task-phase earns per-task time above the floor" do
      # Sized from the live failure: 23 tasks under a flat 50-min ceiling were
      # cut one minute short of the last task.
      plan = make_plan([make_task_phase(1, 23)])
      tp = hd(plan.task_phases)

      assert Chunking.deadline_ms({:task_phase, tp}, plan) ==
               23 * Config.implement_chunk_timeout_per_task()

      assert Chunking.deadline_ms({:task_phase, tp}, plan) > Config.phase_timeout()
    end

    test "the sweep is sized by its leftovers, the unstructured fallback by every unchecked task" do
      plan = make_plan([make_task_phase(1, 30), make_task_phase(2, 2, true)], false)
      leftovers = TaskPlan.incomplete(plan)
      assert length(leftovers) == 30

      assert Chunking.deadline_ms({:sweep, leftovers}, plan) ==
               30 * Config.implement_chunk_timeout_per_task()

      assert Chunking.deadline_ms(:whole_list, plan) ==
               30 * Config.implement_chunk_timeout_per_task()

      assert Chunking.deadline_ms({:sweep, Enum.take(leftovers, 1)}, plan) ==
               Config.phase_timeout()
    end
  end

  describe "row D — session died (034)" do
    @died %{kind: :start_failed, excerpt: "corrupt config"}

    defp dispatched_first_d do
      state = Chunking.start(five_phase_plan())
      {:dispatch, {:task_phase, tp1}, state1} = Chunking.next(state, %{})
      {tp1, state1}
    end

    test "first death re-dispatches the same scope with the flag set, consuming a session" do
      {tp1, state1} = dispatched_first_d()
      refute state1.session_died_retried?

      assert {:dispatch, {:task_phase, ^tp1}, state2} =
               Chunking.next(state1, %{outcome: :error, session_died: @died})

      assert state2.session_died_retried?
      assert state2.sessions_used == state1.sessions_used + 1
      assert state2.cursor == state1.cursor
    end

    test "a second death fails with the dead session's detail and the scope's ref" do
      {tp1, state1} = dispatched_first_d()
      {:dispatch, _, state2} = Chunking.next(state1, %{outcome: :error, session_died: @died})

      assert {:failed, {:session_died, %TaskPhaseRef{ordinal: ordinal}, @died}, _} =
               Chunking.next(state2, %{outcome: :error, session_died: @died})

      assert ordinal == tp1.ordinal
    end

    test "a drain suppresses the retry" do
      {_tp1, state1} = dispatched_first_d()

      assert {:failed, {:session_died, %TaskPhaseRef{}, @died}, _} =
               Chunking.next(state1, %{outcome: :error, session_died: @died, drain?: true})
    end

    test "ceiling reached fails as :session_ceiling" do
      state = %ChunkState{Chunking.start(five_phase_plan()) | ceiling: 1}
      {:dispatch, _scope, state1} = Chunking.next(state, %{})

      assert {:failed, {:session_ceiling, 1}, _} =
               Chunking.next(state1, %{outcome: :error, session_died: @died})
    end

    test "branch drift still wins" do
      {_tp1, state1} = dispatched_first_d()
      d = %{expected: "a", observed: "b"}

      assert {:failed, {:branch_drift, :implement, ^d}, _} =
               Chunking.next(state1, %{outcome: :error, session_died: @died, branch_drift: d})
    end

    test "the flag resets when the cursor advances" do
      {tp1, state1} = dispatched_first_d()
      {:dispatch, _, state2} = Chunking.next(state1, %{outcome: :error, session_died: @died})
      assert state2.session_died_retried?

      plan_after = complete_task_phase(five_phase_plan(), tp1.ordinal)

      assert {:dispatch, {:task_phase, _}, state3} =
               Chunking.next(state2, %{outcome: :ok, plan: plan_after})

      refute state3.session_died_retried?
    end

    test "failure_sentence/1 renders the CLI's message" do
      ref = %TaskPhaseRef{ordinal: 3, number: "3", title: "Polish"}

      assert Chunking.failure_sentence({:session_died, ref, @died}) ==
               ~s(task-phase 3 "Polish" session failed to start: corrupt config)
    end
  end

  describe "no untrusted-workspace row (039)" do
    test "an untrusted_workspace signal is ignored — the outcome rows decide" do
      state = Chunking.start(five_phase_plan())
      obs = %{workspace: "/x/repo", kinds: ["permissions.allow"]}

      assert Chunking.next(state, %{outcome: :ok, untrusted_workspace: obs}) ==
               Chunking.next(state, %{outcome: :ok})
    end
  end

  describe "row M — missing dependency (063)" do
    @missing ["libpq-dev"]
    @reason {:needs_human, {:missing_dependencies, ["libpq-dev"]}}

    defp dispatched_first_m do
      {:dispatch, _scope, state1} = Chunking.next(Chunking.start(five_phase_plan()), %{})
      state1
    end

    test "escalates and does not dispatch another session" do
      state1 = dispatched_first_m()

      assert {:escalated, @reason, state2} =
               Chunking.next(state1, %{outcome: :ok, missing_dependencies: @missing})

      assert state2.sessions_used == state1.sessions_used
    end

    test "067: declared capabilities ride the reason" do
      assert {:escalated,
              {:needs_human,
               {:missing_dependencies, ["playwright"],
                [declared_capabilities: [{"playwright", :web}]]}}, _} =
               Chunking.next(dispatched_first_m(), %{
                 outcome: :ok,
                 missing_dependencies: ["playwright"],
                 declared_capabilities: [{"playwright", :web}]
               })
    end

    test "wins over the background-wait and outcome rows" do
      state1 = dispatched_first_m()

      assert {:escalated, @reason, _} =
               Chunking.next(state1, %{
                 outcome: :error,
                 missing_dependencies: @missing,
                 backgrounded: ["mix test"]
               })

      assert {:escalated, @reason, _} =
               Chunking.next(state1, %{
                 outcome: :exhausted,
                 missing_dependencies: @missing
               })
    end

    test "loses to branch drift and session death" do
      state1 = dispatched_first_m()
      d = %{expected: "feature/001-s", observed: "other"}

      assert {:failed, {:branch_drift, :implement, ^d}, _} =
               Chunking.next(state1, %{
                 outcome: :error,
                 branch_drift: d,
                 missing_dependencies: @missing
               })

      died = %{kind: :start_failed, excerpt: "corrupt config"}

      assert {:dispatch, _, _} =
               Chunking.next(state1, %{
                 outcome: :error,
                 session_died: died,
                 missing_dependencies: @missing
               })
    end
  end

  # ---- feature 071 — row 4 names the deadline when the last session was cut ---------

  describe "row 4 with a :deadline signal (071)" do
    @cut %{deadline_ms: 3_000_000, running: %{name: "Bash", command: "mix test", running_ms: 9}}

    test "the stuck streak fails as deadline_exceeded carrying the no-progress limit" do
      limit = Config.implement_no_progress_limit()
      state = Chunking.start(five_phase_plan())
      {:dispatch, {:task_phase, _tp1}, state1} = Chunking.next(state, %{})
      {_scopes, brink} = fold_no_progress_to_brink(state1)

      assert {:failed, {:deadline_exceeded, ref, d}, _state} =
               Chunking.next(brink, %{outcome: :exhausted, progress?: false, deadline: @cut})

      assert ref == %TaskPhaseRef{ordinal: 1, number: "1", title: "Phase 1"}
      assert d == Map.put(@cut, :no_progress, limit)
    end

    test "same condition and moment as without the signal; the state is identical" do
      state = Chunking.start(five_phase_plan())
      {:dispatch, {:task_phase, _tp1}, state1} = Chunking.next(state, %{})
      {_scopes, brink} = fold_no_progress_to_brink(state1)

      assert {:failed, {:stuck_task_phase, _, _}, plain} =
               Chunking.next(brink, %{outcome: :exhausted, progress?: false})

      assert {:failed, {:deadline_exceeded, _, _}, cut} =
               Chunking.next(brink, %{outcome: :exhausted, progress?: false, deadline: @cut})

      assert plain == cut
    end

    test "before the limit the signal changes nothing: the scope is re-dispatched" do
      state = Chunking.start(five_phase_plan())
      {:dispatch, {:task_phase, tp1}, state1} = Chunking.next(state, %{})

      signals = %{outcome: :exhausted, progress?: false}

      assert Chunking.next(state1, Map.put(signals, :deadline, @cut)) ==
               Chunking.next(state1, signals)

      assert {:dispatch, {:task_phase, ^tp1}, _} = Chunking.next(state1, signals)
    end

    test "a cleared (nil) deadline is the pre-071 reason" do
      state = Chunking.start(five_phase_plan())
      {:dispatch, {:task_phase, _}, state1} = Chunking.next(state, %{})
      {_scopes, brink} = fold_no_progress_to_brink(state1)

      assert {:failed, {:stuck_task_phase, _, _}, _} =
               Chunking.next(brink, %{outcome: :exhausted, progress?: false, deadline: nil})
    end

    test "progress with the signal still continues, never fails" do
      state = Chunking.start(five_phase_plan())
      {:dispatch, {:task_phase, _}, state1} = Chunking.next(state, %{})

      assert {:dispatch, _, _} =
               Chunking.next(state1, %{outcome: :exhausted, progress?: true, deadline: @cut})
    end

    test "failure_sentence/1 renders the deadline reason" do
      ref = %TaskPhaseRef{ordinal: 3, number: "3", title: "Polish"}
      d = Map.put(@cut, :no_progress, 2)

      assert Chunking.failure_sentence({:deadline_exceeded, ref, d}) ==
               ~s(task-phase 3 "Polish" deadline exceeded after 50 min ) <>
                 "(last command still running for <1 min: mix test); " <>
                 "no progress in 2 consecutive sessions"
    end
  end
end
