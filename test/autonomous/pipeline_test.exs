defmodule Autonomous.PipelineTest do
  use ExUnit.Case, async: true

  alias Autonomous.{Pipeline, Severity}

  @advances %{
    specify: :clarify,
    clarify: :plan,
    plan: :tasks,
    tasks: :analyze,
    analyze: :implement,
    implement: :converge
  }

  test "phases/0 is the ordered run list and first/0 is its head" do
    assert Pipeline.phases() ==
             [:specify, :clarify, :plan, :tasks, :analyze, :implement, :converge]

    assert Pipeline.first() == :specify
  end

  describe "phase?/1" do
    test "true for every member of phases/0" do
      for phase <- Pipeline.phases() do
        assert Pipeline.phase?(phase)
      end
    end

    test "false for a non-phase atom" do
      refute Pipeline.phase?(:bogus)
    end
  end

  describe "parse/1" do
    test "returns {:ok, phase} for every member of phases/0, as a string" do
      for phase <- Pipeline.phases() do
        assert Pipeline.parse(Atom.to_string(phase)) == {:ok, phase}
      end
    end

    test "returns :error for a string naming no known phase (never String.to_atom/1)" do
      assert Pipeline.parse("bogus") == :error
    end

    test "returns :error for a string naming a real but non-ordered atom (e.g. :done)" do
      assert Pipeline.parse("done") == :error
    end

    test "returns :error for a non-string" do
      assert Pipeline.parse(nil) == :error
      assert Pipeline.parse(:specify) == :error
    end
  end

  describe "step_of/1" do
    test "matches each phase's 1-indexed position in phases/0" do
      for {phase, step} <- Enum.with_index(Pipeline.phases(), 1) do
        assert Pipeline.step_of(phase) == step
      end
    end

    test "boundaries" do
      assert Pipeline.step_of(:specify) == 1
      assert Pipeline.step_of(:converge) == 7
    end
  end

  describe "next/3 — :ok advances each phase" do
    for {phase, expected} <- @advances do
      test "#{phase} advances to #{expected}" do
        assert Pipeline.next(unquote(phase), :ok, %{}) == {:cont, unquote(expected)}
      end
    end

    test "converge reaches :done" do
      assert Pipeline.next(:converge, :ok, %{}) == {:done, :done}
    end
  end

  describe "next/3 — :error fails from every phase" do
    for phase <- [:specify, :clarify, :plan, :tasks, :analyze, :implement, :converge] do
      test "#{phase} + :error -> failed" do
        assert Pipeline.next(unquote(phase), :error, %{}) == {:failed, {unquote(phase), :error}}
      end
    end
  end

  describe "clarify gate" do
    test "needs_human? at clarify escalates" do
      assert Pipeline.next(:clarify, :ok, %{needs_human?: true}) == {:escalated, :needs_human}
    end

    test "needs_human? false at clarify still advances" do
      assert Pipeline.next(:clarify, :ok, %{needs_human?: false}) == {:cont, :plan}
    end

    test "needs_human? on a non-clarify phase does NOT escalate" do
      assert Pipeline.next(:specify, :ok, %{needs_human?: true}) == {:cont, :clarify}
      assert Pipeline.next(:analyze, :ok, %{needs_human?: true}) == {:cont, :implement}
    end
  end

  describe "analyze gate" do
    test "critical? at analyze halts" do
      assert Pipeline.next(:analyze, :ok, %{critical?: true}) == {:halted, :critical_finding}

      # Constitution 4.0.0: the exhaustion policy governs Critical on exactly
      # the same terms as High. `:escalate` (and its absence) still halts, so
      # every default run behaves as it always did.
      assert Pipeline.next(:analyze, :ok, %{
               critical?: true,
               exhausted?: true,
               exhaustion_policy: :escalate
             }) == {:halted, :critical_finding}

      # An exhausted loop plus an explicit `:proceed` is the one combination
      # that advances past it.
      assert Pipeline.next(:analyze, :ok, %{
               critical?: true,
               exhausted?: true,
               exhaustion_policy: :proceed
             }) == {:cont, :implement}

      # `:proceed` alone never advances a Critical — the loop must have spent
      # its attempts on that very finding first.
      assert Pipeline.next(:analyze, :ok, %{critical?: true, exhaustion_policy: :proceed}) ==
               {:halted, :critical_finding}

      assert Pipeline.next(:analyze, :ok, %{
               critical?: true,
               exhausted?: false,
               exhaustion_policy: :proceed
             }) == {:halted, :critical_finding}
    end

    test "critical? false at analyze advances" do
      assert Pipeline.next(:analyze, :ok, %{critical?: false}) == {:cont, :implement}
    end

    test "critical? on a non-analyze phase does NOT halt" do
      assert Pipeline.next(:clarify, :ok, %{critical?: true}) == {:cont, :plan}
    end
  end

  describe "analyze high gate" do
    test "high? at analyze escalates for a human" do
      assert Pipeline.next(:analyze, :ok, %{high?: true}) == {:escalated, :high_findings}

      # Feature 021 regression pin (SC-002): the exhaustion policy — absent,
      # or explicitly :escalate — must not change this pre-021 case.
      assert Pipeline.next(:analyze, :ok, %{high?: true, exhaustion_policy: :escalate}) ==
               {:escalated, :high_findings}

      assert Pipeline.next(:analyze, :ok, %{high?: true, exhausted?: true}) ==
               {:escalated, :high_findings}
    end

    test "critical? outranks high? (halt beats escalate)" do
      assert Pipeline.next(:analyze, :ok, %{critical?: true, high?: true}) ==
               {:halted, :critical_finding}
    end

    test "high? on a non-analyze phase does NOT escalate" do
      assert Pipeline.next(:plan, :ok, %{high?: true}) == {:cont, :tasks}
    end
  end

  # The run's severity threshold is one knob: it decides both when
  # auto-remediation runs and when the gate diverts to a human (amended
  # Constitution Principle V, 017 FR-006).
  describe "analyze gate severity threshold" do
    test "an absent threshold defaults to :high — the pre-threshold gate exactly" do
      assert Pipeline.next(:analyze, :ok, %{high?: true}) == {:escalated, :high_findings}

      assert Pipeline.next(:analyze, :ok, %{high?: true, gate_threshold: :high}) ==
               {:escalated, :high_findings}

      # Feature 021 regression pin (SC-002): an absent/explicit-:escalate
      # exhaustion policy must not change this pre-021, pre-threshold case
      # even once exhausted.
      assert Pipeline.next(:analyze, :ok, %{
               high?: true,
               gate_threshold: :high,
               exhausted?: true,
               exhaustion_policy: :escalate
             }) == {:escalated, :high_findings}
    end

    test "threshold :critical lets a High finding advance instead of escalating" do
      assert Pipeline.next(:analyze, :ok, %{high?: true, gate_threshold: :critical}) ==
               {:cont, :implement}
    end

    test "threshold :critical still halts on a Critical finding" do
      assert Pipeline.next(:analyze, :ok, %{critical?: true, gate_threshold: :critical}) ==
               {:halted, :critical_finding}

      assert Pipeline.next(:analyze, :ok, %{
               critical?: true,
               high?: true,
               gate_threshold: :critical
             }) == {:halted, :critical_finding}
    end

    test "Critical outranks every threshold, so it always halts" do
      for threshold <- [:low, :medium, :high, :critical] do
        assert Pipeline.next(:analyze, :ok, %{critical?: true, gate_threshold: threshold}) ==
                 {:halted, :critical_finding}
      end
    end

    test "a threshold below :high creates no new terminal state (FR-006)" do
      for threshold <- [:low, :medium] do
        assert Pipeline.next(:analyze, :ok, %{high?: true, gate_threshold: threshold}) ==
                 {:escalated, :high_findings}

        # Low/Medium findings have no gate signal at all, so they advance —
        # exactly as they do today.
        assert Pipeline.next(:analyze, :ok, %{gate_threshold: threshold}) == {:cont, :implement}
      end
    end
  end

  # Feature 021: the exhaustion policy reaches row 3 of the amended analyze
  # gate only when the loop actually exhausted its attempts on a High finding
  # the threshold would otherwise escalate. Absent signals (`exhausted?`,
  # `exhaustion_policy`) must reproduce the pre-021 gate exactly.
  describe "exhaustion policy gate (feature 021)" do
    test "high? + exhausted? + policy :proceed at threshold :high advances (FR-004)" do
      assert Pipeline.next(:analyze, :ok, %{
               high?: true,
               exhausted?: true,
               exhaustion_policy: :proceed,
               gate_threshold: :high
             }) == {:cont, :implement}
    end

    test "the same signals with exhaustion_policy :escalate still escalates (FR-003)" do
      assert Pipeline.next(:analyze, :ok, %{
               high?: true,
               exhausted?: true,
               exhaustion_policy: :escalate,
               gate_threshold: :high
             }) == {:escalated, :high_findings}
    end

    test "the same signals with exhausted? absent still escalates (SC-002)" do
      assert Pipeline.next(:analyze, :ok, %{
               high?: true,
               exhaustion_policy: :proceed,
               gate_threshold: :high
             }) == {:escalated, :high_findings}
    end

    test "the same signals with exhaustion_policy absent still escalates (FR-002 default)" do
      assert Pipeline.next(:analyze, :ok, %{
               high?: true,
               exhausted?: true,
               gate_threshold: :high
             }) == {:escalated, :high_findings}
    end

    test "exhausted? + policy :proceed at a below-threshold gate_threshold advances anyway (row 2, unchanged)" do
      assert Pipeline.next(:analyze, :ok, %{
               high?: true,
               exhausted?: true,
               exhaustion_policy: :escalate,
               gate_threshold: :critical
             }) == {:cont, :implement}
    end

    # Constitution 4.0.0 replaces 021's I1 ("critical? always halts"): no
    # *threshold* lets a Critical through — it is the top of the ordering, so
    # there is nothing to raise the floor above — and only the exhaustion
    # policy, on an exhausted loop, can. Every other cell still halts.
    test "I1 — critical? halts at every threshold; only exhausted + :proceed advances it" do
      for threshold <- Severity.values(),
          policy <- [:escalate, :proceed],
          exhausted? <- [true, false] do
        signals = %{
          critical?: true,
          high?: true,
          gate_threshold: threshold,
          exhaustion_policy: policy,
          exhausted?: exhausted?
        }

        expected =
          if exhausted? and policy == :proceed,
            do: {:cont, :implement},
            else: {:halted, :critical_finding}

        assert Pipeline.next(:analyze, :ok, signals) == expected
      end
    end

    # The bound that survives 4.0.0: with the loop off or at its default
    # policy — i.e. every run that did not explicitly opt in — a Critical
    # halts exactly as it did before, at every threshold.
    test "I1b — policy :escalate (and its absence) halts Critical at every threshold" do
      for threshold <- Severity.values(), exhausted? <- [true, false] do
        base = %{critical?: true, high?: true, gate_threshold: threshold, exhausted?: exhausted?}

        assert Pipeline.next(:analyze, :ok, base) == {:halted, :critical_finding}

        assert Pipeline.next(:analyze, :ok, Map.put(base, :exhaustion_policy, :escalate)) ==
                 {:halted, :critical_finding}
      end
    end

    test "I2 — exhausted? absent or false reproduces the pre-021 outcome for the same map" do
      base = %{high?: true, gate_threshold: :high}

      for exhausted? <- [nil, false],
          policy <- [:escalate, :proceed] do
        signals =
          base
          |> Map.put(:exhaustion_policy, policy)
          |> then(fn s ->
            if is_nil(exhausted?), do: s, else: Map.put(s, :exhausted?, exhausted?)
          end)

        assert Pipeline.next(:analyze, :ok, signals) == {:escalated, :high_findings}
      end
    end

    test "I3 — policy :escalate reproduces the pre-021 outcome for the same map, exhausted or not" do
      for threshold <- Severity.values(), exhausted? <- [true, false] do
        signals = %{
          high?: true,
          gate_threshold: threshold,
          exhaustion_policy: :escalate,
          exhausted?: exhausted?
        }

        expected =
          if Severity.at_or_above?(:high, threshold),
            do: {:escalated, :high_findings},
            else: {:cont, :implement}

        assert Pipeline.next(:analyze, :ok, signals) == expected
      end
    end

    test "I4 — the policy never changes a non-analyze phase's outcome" do
      for phase <- [:specify, :clarify, :plan, :tasks, :implement, :converge] do
        assert Pipeline.next(phase, :ok, %{
                 high?: true,
                 exhausted?: true,
                 exhaustion_policy: :proceed
               }) == Pipeline.next(phase, :ok, %{})
      end
    end

    test "I4 — the policy never changes an :error outcome at analyze" do
      assert Pipeline.next(:analyze, :error, %{
               high?: true,
               exhausted?: true,
               exhaustion_policy: :proceed
             }) == {:failed, {:analyze, :error}}
    end
  end

  describe "artifact gate" do
    test "a missing artifact fails the phase that should have written it" do
      for {phase, artifact} <- [
            {:plan, "specs/**/plan.md"},
            {:tasks, "specs/**/tasks.md"},
            {:implement, "implementation changes"}
          ] do
        assert Pipeline.next(phase, :ok, %{missing_artifact: artifact}) ==
                 {:failed, {:missing_artifact, phase, artifact}}
      end
    end

    test "no missing_artifact signal advances normally" do
      assert Pipeline.next(:plan, :ok, %{}) == {:cont, :tasks}
    end

    # The false-green this gate exists to close: a phase can refuse or ask an
    # unanswerable question and still return a perfectly successful transcript.
    test "a successful outcome does not rescue a phase that wrote nothing" do
      assert Pipeline.next(:plan, :ok, %{missing_artifact: "specs/**/plan.md"}) ==
               {:failed, {:missing_artifact, :plan, "specs/**/plan.md"}}
    end

    # Existence was never the question: `setup-plan.sh` puts the template on
    # disk before the model writes a word, so the gate has to be able to say
    # "this file is scaffolding" as well as "this file is absent".
    test "an artifact left as the untouched template fails the same way" do
      assert Pipeline.next(:plan, :ok, %{
               missing_artifact: "plan.md (unfilled template)",
               unfilled_artifact?: true
             }) == {:failed, {:missing_artifact, :plan, "plan.md (unfilled template)"}}
    end
  end

  describe "incomplete-session gate" do
    test "outstanding work fails the phase that stranded it, by name" do
      for phase <- Pipeline.phases() do
        assert Pipeline.next(phase, :error, %{outstanding_work?: true}) ==
                 {:failed, {:incomplete_session, phase}}
      end
    end

    test "a plain error is unchanged" do
      assert Pipeline.next(:plan, :error, %{}) == {:failed, {:plan, :error}}

      assert Pipeline.next(:plan, :error, %{outstanding_work?: false}) ==
               {:failed, {:plan, :error}}
    end

    # The signal only ever arrives with an :error outcome, but pin that a stray
    # one on an :ok outcome cannot divert a phase that actually succeeded.
    test "the signal does not divert a successful phase" do
      assert Pipeline.next(:plan, :ok, %{outstanding_work?: true}) == {:cont, :tasks}
    end
  end

  describe "background-wait gate (032, US1)" do
    test "a stranded backgrounded command fails the phase, naming the commands" do
      for phase <- Pipeline.phases() do
        assert Pipeline.next(phase, :error, %{outstanding_work?: true, backgrounded: ["mix test"]}) ==
                 {:failed, {:backgrounded_command, phase, ["mix test"]}}
      end
    end

    test "takes precedence over the plain incomplete-session clause" do
      assert Pipeline.next(:implement, :error, %{outstanding_work?: true}) ==
               {:failed, {:incomplete_session, :implement}}

      assert Pipeline.next(:implement, :error, %{
               outstanding_work?: true,
               backgrounded: ["a", "b"]
             }) ==
               {:failed, {:backgrounded_command, :implement, ["a", "b"]}}
    end

    test "an empty list is not a backgrounding" do
      assert Pipeline.next(:plan, :error, %{outstanding_work?: true, backgrounded: []}) ==
               {:failed, {:incomplete_session, :plan}}
    end

    test "branch drift still wins" do
      d = %{expected: "feature/001-s", observed: "other"}

      assert Pipeline.next(:plan, :error, %{branch_drift: d, backgrounded: ["mix test"]}) ==
               {:failed, {:branch_drift, :plan, d}}
    end

    test "the signal does not divert a successful phase" do
      assert Pipeline.next(:plan, :ok, %{backgrounded: ["mix test"]}) == {:cont, :tasks}
    end
  end

  describe "branch-drift gate (027, US2)" do
    test "branch drift fails the phase that caused it, by name, from every phase" do
      d = %{expected: "feature/001-s", observed: "other"}

      for phase <- Pipeline.phases() do
        assert Pipeline.next(phase, :error, %{branch_drift: d}) ==
                 {:failed, {:branch_drift, phase, d}}
      end
    end

    # Drift is checked ahead of every other error signal — a session that both
    # drifted AND left work outstanding is reported as drift, never the
    # incomplete-session reason.
    test "drift takes precedence over the incomplete-session signal" do
      d = %{expected: "feature/001-s", observed: {:detached, "abc1234"}}

      assert Pipeline.next(:plan, :error, %{branch_drift: d, outstanding_work?: true}) ==
               {:failed, {:branch_drift, :plan, d}}
    end

    # The signal only ever arrives with an :error outcome, but pin that a
    # stray one on an :ok outcome cannot divert a phase that actually
    # succeeded.
    test "the signal does not divert a successful phase" do
      d = %{expected: "feature/001-s", observed: "other"}
      assert Pipeline.next(:plan, :ok, %{branch_drift: d}) == {:cont, :tasks}
    end
  end

  describe "converge gate" do
    test "not_ready? at converge fails instead of reaching :done" do
      assert Pipeline.next(:converge, :ok, %{not_ready?: true}) == {:failed, :converge_not_ready}
    end

    test "not_ready? false at converge reaches :done" do
      assert Pipeline.next(:converge, :ok, %{not_ready?: false}) == {:done, :done}
    end

    test "not_ready? on a non-converge phase does NOT fail" do
      assert Pipeline.next(:plan, :ok, %{not_ready?: true}) == {:cont, :tasks}
    end
  end

  test "error takes precedence over gate signals" do
    assert Pipeline.next(:clarify, :error, %{needs_human?: true}) == {:failed, {:clarify, :error}}
    assert Pipeline.next(:analyze, :error, %{critical?: true}) == {:failed, {:analyze, :error}}
  end

  test "next/3 defaults signals to empty map (arity-2 friendly call)" do
    assert Pipeline.next(:specify, :ok) == {:cont, :clarify}
  end

  test "a full happy-path walk reaches :done" do
    walk = fn phase, walk ->
      case Pipeline.next(phase, :ok, %{}) do
        {:cont, next} -> walk.(next, walk)
        terminal -> terminal
      end
    end

    assert walk.(Pipeline.first(), walk) == {:done, :done}
  end

  describe "session-death gate order (034, C3)" do
    @died %{kind: :start_failed, excerpt: "corrupt config"}

    test "a session death fails the phase with the detail" do
      for phase <- Pipeline.phases() do
        assert Pipeline.next(phase, :error, %{session_died: @died}) ==
                 {:failed, {:session_died, phase, @died}}
      end
    end

    test "a cleared (nil) session_died is not a death" do
      assert Pipeline.next(:plan, :error, %{session_died: nil}) ==
               Pipeline.next(:plan, :error, %{})
    end

    test "branch drift beats session death" do
      d = %{expected: "a", observed: "b"}

      assert Pipeline.next(:plan, :error, %{branch_drift: d, session_died: @died}) ==
               {:failed, {:branch_drift, :plan, d}}
    end

    test "session death beats backgrounded and outstanding work" do
      assert Pipeline.next(:plan, :error, %{
               session_died: @died,
               backgrounded: ["mix test"],
               outstanding_work?: true
             }) == {:failed, {:session_died, :plan, @died}}
    end

    test "non-death error paths are unchanged" do
      assert Pipeline.next(:plan, :error, %{outstanding_work?: true}) ==
               {:failed, {:incomplete_session, :plan}}

      assert Pipeline.next(:plan, :error, %{}) == {:failed, {:plan, :error}}
    end
  end

  # 039: the untrusted-workspace gate was strict-only and is gone — an
  # observation is warn-only and never reaches Pipeline as a failure reason.
  describe "no untrusted-workspace gate (039)" do
    @obs %{workspace: "/x/repo", kinds: ["permissions.allow"]}

    test "an untrusted_workspace signal changes nothing" do
      for phase <- Pipeline.phases() do
        assert Pipeline.next(phase, :error, %{untrusted_workspace: @obs}) ==
                 Pipeline.next(phase, :error, %{})
      end
    end
  end

  describe "missing-dependency escalation (063)" do
    test "implement and converge escalate with the names, under :ok and :error" do
      for phase <- [:implement, :converge], outcome <- [:ok, :error] do
        assert Pipeline.next(phase, outcome, %{missing_dependencies: ["libpq-dev", "protoc"]}) ==
                 {:escalated, {:needs_human, {:missing_dependencies, ["libpq-dev", "protoc"]}}}
      end
    end

    test "an empty name list still escalates" do
      assert Pipeline.next(:implement, :ok, %{missing_dependencies: []}) ==
               {:escalated, {:needs_human, {:missing_dependencies, []}}}
    end

    test "067: declared capabilities ride the reason" do
      signals = %{
        missing_dependencies: ["playwright"],
        declared_capabilities: [{"playwright", :web}]
      }

      for phase <- [:implement, :converge] do
        assert Pipeline.next(phase, :ok, signals) ==
                 {:escalated,
                  {:needs_human,
                   {:missing_dependencies, ["playwright"],
                    [declared_capabilities: [{"playwright", :web}]]}}}
      end
    end

    test "the signal is ignored for every other phase" do
      for phase <- [:specify, :clarify, :plan, :tasks, :analyze] do
        refute match?(
                 {:escalated, {:needs_human, {:missing_dependencies, _}}},
                 Pipeline.next(phase, :ok, %{missing_dependencies: ["x"]})
               )
      end
    end

    test "the clarify :needs_human gate is unchanged" do
      assert Pipeline.next(:clarify, :ok, %{needs_human?: true}) == {:escalated, :needs_human}
    end
  end

  describe "next/3 parity with the table before session_gate/3 was extracted (070)" do
    test "every phase × outcome × signal combination returns the captured transition" do
      mismatches =
        for {{phase, outcome, signals} = input, expected} <- Autonomous.PipelineParity.expected(),
            actual = Pipeline.next(phase, outcome, signals),
            actual != expected,
            do: {input, expected, actual}

      assert Enum.take(mismatches, 5) == []
    end
  end

  describe "session_gate/3 (070)" do
    @drift %{expected: "feature/001-a", actual: "main"}
    @death %{kind: :ended_early, excerpt: "boom"}
    @everything %{
      missing_dependencies: ["libfoo"],
      branch_drift: @drift,
      session_died: @death,
      backgrounded: ["npm test"],
      outstanding_work?: true,
      missing_artifact: "fix.md"
    }

    test "nil when no session gate applies, leaving the phase's own gates to decide" do
      for phase <- [:specify, :clarify, :analyze, :converge, :assess, :review, :fix, :test] do
        assert Pipeline.session_gate(phase, :ok, %{}) == nil
        assert Pipeline.session_gate(phase, :ok, %{needs_human?: true, not_ready?: true}) == nil
      end
    end

    test "gates apply in the existing order" do
      assert Pipeline.session_gate(:fix, :error, @everything) ==
               {:escalated, {:needs_human, {:missing_dependencies, ["libfoo"]}}}

      signals = Map.delete(@everything, :missing_dependencies)

      assert Pipeline.session_gate(:fix, :error, signals) ==
               {:failed, {:branch_drift, :fix, @drift}}

      signals = Map.delete(signals, :branch_drift)

      assert Pipeline.session_gate(:fix, :error, signals) ==
               {:failed, {:session_died, :fix, @death}}

      signals = Map.delete(signals, :session_died)

      assert Pipeline.session_gate(:fix, :error, signals) ==
               {:failed, {:backgrounded_command, :fix, ["npm test"]}}

      signals = Map.delete(signals, :backgrounded)

      assert Pipeline.session_gate(:fix, :error, signals) ==
               {:failed, {:incomplete_session, :fix}}

      signals = Map.delete(signals, :outstanding_work?)

      assert Pipeline.session_gate(:fix, :error, signals) == {:failed, {:fix, :error}}

      assert Pipeline.session_gate(:fix, :ok, signals) ==
               {:failed, {:missing_artifact, :fix, "fix.md"}}
    end

    test "missing dependencies are read only from phases that scan for them" do
      signals = %{missing_dependencies: ["libfoo"]}

      for phase <- [:implement, :converge, :assess, :review, :fix, :test] do
        assert {:escalated, _} = Pipeline.session_gate(phase, :ok, signals)
      end

      for phase <- [:specify, :clarify, :plan, :tasks, :analyze] do
        assert Pipeline.session_gate(phase, :ok, signals) == nil
      end
    end
  end

  describe "workflow-aware accessors (070)" do
    test "phases/1 lists each workflow; the old forms stay spec-driven" do
      assert Pipeline.phases(:sdd) == Pipeline.phases()
      assert Pipeline.phases(:bugfix) == [:assess, :review, :fix, :test]
      assert Pipeline.first(:sdd) == :specify
      assert Pipeline.first(:bugfix) == :assess
    end

    test "phase?/2 and parse/2 answer for the given workflow only" do
      assert Pipeline.phase?(:review, :bugfix)
      refute Pipeline.phase?(:plan, :bugfix)
      refute Pipeline.phase?(:review, :sdd)
      refute Pipeline.phase?(:review)

      assert Pipeline.parse("fix", :bugfix) == {:ok, :fix}
      assert Pipeline.parse("plan", :bugfix) == :error
      assert Pipeline.parse("fix", :sdd) == :error
      assert Pipeline.parse("fix") == :error
      assert Pipeline.parse(nil, :bugfix) == :error
    end

    test "step_of/2 numbers within the workflow" do
      assert Pipeline.step_of(:assess, :bugfix) == 1
      assert Pipeline.step_of(:test, :bugfix) == 4
      assert Pipeline.step_of(:plan, :sdd) == Pipeline.step_of(:plan)
    end

    test "next/3 knows only the spec-driven phases" do
      phase = String.to_existing_atom("assess")
      assert_raise FunctionClauseError, fn -> Pipeline.next(phase, :ok, %{}) end
    end
  end

  describe "deadline gate (071)" do
    @cut %{deadline_ms: 3_000_000, running: %{name: "Bash", command: "mix test", running_ms: 1}}
    @dead %{kind: :ended_early, excerpt: "boom"}

    test "a cut session fails the phase naming the deadline, whatever the phase" do
      for phase <- Pipeline.phases() do
        assert Pipeline.next(phase, :error, %{deadline: @cut}) ==
                 {:failed, {:deadline_exceeded, phase, @cut}}
      end

      for phase <- Pipeline.phases(:bugfix) do
        assert Pipeline.session_gate(phase, :error, %{deadline: @cut}) ==
                 {:failed, {:deadline_exceeded, phase, @cut}}
      end
    end

    test "without the signal, or with it cleared, the error cell is unchanged" do
      assert Pipeline.next(:plan, :error, %{}) == {:failed, {:plan, :error}}
      assert Pipeline.next(:plan, :error, %{deadline: nil}) == {:failed, {:plan, :error}}
    end

    test "precedence: dependencies, drift and death beat the deadline; it beats the rest" do
      drift = %{expected: "a", observed: "b"}

      assert {:escalated, _} =
               Pipeline.next(:implement, :error, %{deadline: @cut, missing_dependencies: ["x"]})

      assert Pipeline.next(:plan, :error, %{deadline: @cut, branch_drift: drift}) ==
               {:failed, {:branch_drift, :plan, drift}}

      assert Pipeline.next(:plan, :error, %{deadline: @cut, session_died: @dead}) ==
               {:failed, {:session_died, :plan, @dead}}

      assert Pipeline.next(:plan, :error, %{
               deadline: @cut,
               backgrounded: ["mix test"],
               outstanding_work?: true,
               missing_artifact: "plan.md"
             }) == {:failed, {:deadline_exceeded, :plan, @cut}}
    end

    test "session_gate/3 reaches bugfix phases through the same clause" do
      assert Pipeline.session_gate(:test, :error, %{deadline: @cut}) ==
               {:failed, {:deadline_exceeded, :test, @cut}}

      assert Pipeline.session_gate(:test, :error, %{deadline: @cut, session_died: @dead}) ==
               {:failed, {:session_died, :test, @dead}}
    end

    test "an ok session never reads the deadline" do
      assert Pipeline.session_gate(:test, :ok, %{deadline: @cut}) == nil
    end
  end
end
