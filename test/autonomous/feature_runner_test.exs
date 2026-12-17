defmodule Autonomous.FeatureRunnerTest do
  # async: false — installs the global fake ACP provider config.
  use ExUnit.Case, async: false

  alias Jido.{AgentServer, Signal}

  alias Autonomous.{
    FakeAcp,
    Feature,
    FeatureAgent,
    FeatureRunner,
    Ledger,
    RunContext,
    Worktree
  }

  # One scripted agent drives every phase. `rules` branch on the prompt (first match
  # wins, so the specific ones come first) and the base session is what every other
  # prompt gets. Like the real CLI, a session writes its phase's artifacts into its cwd
  # (`phase_artifacts`) — the artifact gates read the tree, and a fake that writes
  # nothing is exactly the false-green they exist to catch.
  @clean_analyze ~s({"summary":"clean","findings":[]})
  @plan_template Path.expand("../fixtures/templates/plan-template.md", __DIR__)
  @escalate_clarify "Reviewed the spec.\n\n## NEEDS HUMAN\nProration semantics unspecified."

  # The artifacts of the prompt's phase, any extra side effects, then the reply and a cost.
  defp turn(text, extra \\ []),
    do: [%{phase_artifacts: true}] ++ extra ++ [%{text: text}, %{usage: %{cost: 0.10}}]

  # `:lead` — sessions that run before the base one (launch order); `:rules` — rules that
  # take precedence over the standard clarify/describe/analyze/converge replies.
  defp configure_acp(opts \\ []) do
    clarify =
      Keyword.get(opts, :clarify, "Clarified: all ambiguities resolved from the constitution.")

    analyze = Keyword.get(opts, :analyze, @clean_analyze)

    converge =
      Keyword.get(opts, :converge, "Tests green, committed.\n\n## CONVERGE: READY")

    standard = [
      %{match: "clarify reviewer", steps: turn(clarify)},
      %{
        match: "pull-request description",
        steps:
          turn(
            ~s|{"commit_message":"feat(001): built core ledger","pr_title":"Add core ledger","pr_body":"## Summary\\n- built the ledger"}|
          )
      },
      %{match: "/speckit-analyze", steps: turn(analyze)},
      %{match: "ready for human PR review", steps: turn(converge)}
    ]

    FakeAcp.configure(%{
      sessions:
        Keyword.get(opts, :lead, []) ++
          [%{steps: turn("Phase completed."), stop_reason: "end_turn"}],
      rules: Keyword.get(opts, :rules, []) ++ standard
    })
  end

  # A session that fails its turn at the model call (the transient server-drop shape).
  defp dropped_session,
    do: %{steps: [], prompt_error: "API Error: Server error mid-response."}

  defp analyze_high,
    do: ~s({"summary":"gaps","findings":[{"severity":"high","title":"plan.md missing"}]})

  defp analyze_critical,
    do: ~s({"summary":"violation","findings":[{"severity":"critical","title":"float money"}]})

  setup do
    configure_acp()
    on_exit(&FakeAcp.reset/0)
    # `phase_artifacts` writes into the session cwd, which is `Config.repo/0` for a run with no
    # worktree: never let that be this checkout.
    dry_run_repo()
    :ok
  end

  defp feature,
    do: %Feature{
      id: "001",
      number: 1,
      slug: "core-ledger",
      path: "docs/breakdown/001-core-ledger.md"
    }

  # 017's auto-remediation loop defaults to **on**, so every test that uses an
  # at-or-above-threshold analyze finding purely as a mechanism to reach a
  # terminal state must pin it off — otherwise it exercises the loop by
  # accident and the gate's reason arrives decorated (research R16). Tests that
  # are *about* the loop live in analyze_runner_test.exs.
  defp loop_off, do: %RunContext{auto_remediation: false}

  # --- store-backed run_key for tests exercising 018 recording (T032-T034) ---
  defp open_store_run(feature_ids \\ ["001"]) do
    repo_id = "o:feature-runner-test-#{System.unique_integer([:positive])}"

    features =
      Enum.map(feature_ids, fn id ->
        %{
          feature_id: id,
          slug: "feature-#{id}",
          path: "specs/#{id}",
          number: String.to_integer(id),
          group: :backlog,
          created_at: nil
        }
      end)

    {:ok, run_id} =
      Autonomous.Store.Writer.open_run(repo_id, %{
        features: features,
        settings: %{},
        scope: :ad_hoc,
        layout: %{}
      })

    {repo_id, run_id}
  end

  # --- real base repo + worktree for the containment assertions ---
  defp git!(repo, args),
    do: {_, 0} = System.cmd("git", ["-C", repo | args], stderr_to_stdout: true)

  # `:stack_base` builds an extra branch off main carrying its own commit and
  # forks the feature's worktree from it, modelling the stacked workflow's
  # `main <- 000 <- 001` shape.
  defp scaffolded_worktree(opts \\ []) do
    repo = Path.join(System.tmp_dir!(), "fr_repo_#{System.unique_integer([:positive])}")
    root = Path.join(System.tmp_dir!(), "fr_root_#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    File.mkdir_p!(Path.join(repo, ".specify/memory"))
    File.write!(Path.join(repo, ".specify/memory/constitution.md"), "# C\n")
    File.mkdir_p!(Path.join(repo, ".claude/skills"))
    File.write!(Path.join(repo, ".claude/skills/.gitkeep"), "")
    File.write!(Path.join(repo, ".claude/settings.json"), "{}")
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "base"])

    base =
      case Keyword.get(opts, :stack_base) do
        nil ->
          "HEAD"

        branch ->
          git!(repo, ["checkout", "-q", "-b", branch])
          File.write!(Path.join(repo, "below.txt"), "from the branch below\n")
          git!(repo, ["add", "-A"])
          git!(repo, ["commit", "-q", "-m", "below"])
          git!(repo, ["checkout", "-q", "main"])
          branch
      end

    on_exit(fn ->
      File.rm_rf(repo)
      File.rm_rf(root)
    end)

    {:ok, wt} = Worktree.create(feature(), repo: repo, worktree_root: root, base: base)
    wt
  end

  # A dry run has no worktree, so every phase's cwd falls back to
  # `Config.repo()` — which defaults to `"."`, *this* checkout. That made the
  # dry-run test read whatever the working copy happened to contain: with
  # `.specify/feature.json` pointing at the feature last worked on here,
  # `SpecDir.candidates/2`'s `recorded/1` entry resolved the dry run's converge
  # step onto that feature's own `tasks.md`, and any open box in it failed the
  # run with `{:unchecked_tasks, [...]}`. The test asserted nothing about this
  # repo and had no business reading it. Pin `:repo` to a scratch git repo
  # instead: the dry-run fallback is still exercised, but against a tree the
  # test owns. Being under `System.tmp_dir!/0` is also what re-enables
  # `FakeArtifacts` (it refuses to write outside tmp precisely so dry runs
  # could not litter this repo), so the phases now lay down their artifacts
  # the way every worktree-backed test does.
  defp dry_run_repo do
    repo = Path.join(System.tmp_dir!(), "fr_dry_#{System.unique_integer([:positive])}")
    File.mkdir_p!(repo)
    git!(repo, ["init", "-q", "-b", "main"])
    git!(repo, ["config", "user.email", "t@e.com"])
    git!(repo, ["config", "user.name", "T"])
    File.mkdir_p!(Path.join(repo, ".specify/memory"))
    File.write!(Path.join(repo, ".specify/memory/constitution.md"), "# C\n")
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "-q", "-m", "base"])

    prior = Application.get_env(:autonomous, :repo)
    Application.put_env(:autonomous, :repo, repo)

    on_exit(fn ->
      case prior do
        nil -> Application.delete_env(:autonomous, :repo)
        v -> Application.put_env(:autonomous, :repo, v)
      end

      File.rm_rf(repo)
    end)

    repo
  end

  # 063: a session that cannot proceed in the fixed environment says so in this
  # feature's spec.md. `match` (a prompt substring) picks which session writes the section.
  @spec_rel "specs/001-core-ledger/spec.md"
  @needs_human_spec "# Spec\n\n## NEEDS HUMAN\n\n- `libpq-dev` — headers for psycopg\n"

  defp with_marker_hook(match) do
    configure_acp(
      rules: [
        %{
          match: match,
          steps: turn("done", [%{write_file: %{path: @spec_rel, content: @needs_human_spec}}])
        }
      ]
    )
  end

  test "missing dependency (063): an implement session that names one ends :escalated with the names" do
    with_marker_hook("/speckit-implement")
    wt = scaffolded_worktree()
    {:ok, ledger} = Ledger.start_link(name: nil)

    result = FeatureRunner.run(feature(), worktree: wt, ledger: ledger, notify: self())

    reason = {:needs_human, {:missing_dependencies, ["libpq-dev"]}}
    assert result.status == :escalated
    assert result.reason == reason
    assert_received {:feature_finished, "001", :escalated, ^reason}
    # kept for the operator, never removed
    assert File.dir?(wt.path)
    # converge never ran
    refute File.exists?(Path.join(wt.path, ".speckit_logs/07-converge.md"))
  end

  @capability_spec "# Spec\n\n## NEEDS HUMAN\n\n- `playwright` — e2e\n"
  @capability_reason {:needs_human,
                      {:missing_dependencies, ["playwright"],
                       [declared_capabilities: [{"playwright", :web}]]}}

  defp with_capability_hook(match) do
    steps = turn("done", [%{write_file: %{path: @spec_rel, content: @capability_spec}}])
    configure_acp(rules: [%{match: match, steps: steps}])
  end

  test "missing dependency (067): a declared capability escalates with the annotation, not retried" do
    Autonomous.DeclaredEnvFixture.declare(web: "1.65.2")
    with_capability_hook("/speckit-implement")
    wt = scaffolded_worktree()

    result = FeatureRunner.run(feature(), worktree: wt, notify: self())

    assert result.status == :escalated
    assert result.reason == @capability_reason
    reason = @capability_reason
    assert_received {:feature_finished, "001", :escalated, ^reason}
    assert Enum.count(FakeAcp.prompts(), &String.contains?(&1, "/speckit-implement")) == 1
    assert File.read!(spec_path(wt)) == @capability_spec
  end

  test "missing dependency (067): a pre-phase remediation carries the annotation too" do
    Autonomous.DeclaredEnvFixture.declare(web: "1.65.2")
    with_capability_hook("Remediation for feature")
    wt = scaffolded_worktree()

    result =
      FeatureRunner.run(feature(),
        worktree: wt,
        notify: self(),
        remediation_prompt: "Fix the money-type Critical."
      )

    assert result.status == :escalated
    assert result.reason == @capability_reason
  end

  # ---- 063 US2: fix once and continue through the existing resume path ------

  @fixed_env_marker "The environment of this session is fixed"

  defp spec_path(wt), do: Path.join(wt.path, @spec_rel)

  # A resumed run: every session behaves as usual, an implement session additionally runs
  # `implement_steps`.
  defp resume_acp(implement_steps \\ []),
    do:
      configure_acp(rules: [%{match: "/speckit-implement", steps: turn("done", implement_steps)}])

  defp escalate_then_keep_worktree do
    with_marker_hook("/speckit-implement")
    wt = scaffolded_worktree()
    first = FeatureRunner.run(feature(), worktree: wt, notify: self())
    assert first.status == :escalated
    {wt, first}
  end

  test "continue (063): a resume that leaves the section re-escalates with the same names, spec.md untouched" do
    {wt, first} = escalate_then_keep_worktree()
    before = File.read!(spec_path(wt))
    resume_acp()

    second = FeatureRunner.run(feature(), worktree: wt, notify: self(), start_phase: :implement)

    assert second.status == :escalated
    assert second.reason == first.reason
    assert second.reason == {:needs_human, {:missing_dependencies, ["libpq-dev"]}}
    # the orchestrator itself never edits or clears the section
    assert File.read!(spec_path(wt)) == before
  end

  test "continue (063): a resumed session that clears the section proceeds without re-escalating" do
    {wt, _first} = escalate_then_keep_worktree()

    resume_acp([%{write_file: %{path: @spec_rel, content: "# Spec\n"}}])

    second = FeatureRunner.run(feature(), worktree: wt, notify: self(), start_phase: :implement)

    assert second.status == :done
    refute File.dir?(wt.path)
  end

  test "continue (063): the resumed implement prompt carries the resume rule, also from an earlier :from phase" do
    {wt, _} = escalate_then_keep_worktree()
    resume_acp()

    _ = FeatureRunner.run(feature(), worktree: wt, notify: self(), start_phase: :implement)
    [implement | _] = Enum.filter(FakeAcp.prompts(), &String.contains?(&1, "/speckit-implement"))
    assert implement =~ @fixed_env_marker
    assert implement =~ "check each one first"
    assert implement =~ "delete the whole section"

    resume_acp()
    _ = FeatureRunner.run(feature(), worktree: wt, notify: self(), start_phase: :tasks)
    later = Enum.filter(FakeAcp.prompts(), &String.contains?(&1, "/speckit-implement"))
    assert later != []
    assert Enum.all?(later, &(&1 =~ "check each one first"))
  end

  test "continue (063): an :analyze checkpoint resumes analyze without the note; the next implement session decides" do
    {wt, _} = escalate_then_keep_worktree()
    before = File.read!(spec_path(wt))
    resume_acp()

    second = FeatureRunner.run(feature(), worktree: wt, notify: self(), start_phase: :analyze)

    prompts = FakeAcp.prompts()
    analyze = Enum.filter(prompts, &String.contains?(&1, "/speckit-analyze"))
    implement = Enum.filter(prompts, &String.contains?(&1, "/speckit-implement"))

    assert analyze != []
    refute Enum.any?(analyze, &(&1 =~ @fixed_env_marker))
    # the first implement session after it carries the rule and its scan decides
    assert [first_implement | _] = implement
    assert first_implement =~ @fixed_env_marker
    assert second.status == :escalated
    assert second.reason == {:needs_human, {:missing_dependencies, ["libpq-dev"]}}
    assert File.read!(spec_path(wt)) == before
  end

  test "happy path: runs the full pipeline to :done and removes the worktree" do
    wt = scaffolded_worktree()
    {:ok, ledger} = Ledger.start_link(name: nil)

    result = FeatureRunner.run(feature(), worktree: wt, ledger: ledger, notify: self())

    assert result.status == :done
    assert result.cost_total > 0
    assert_received {:feature_finished, "001", :done, _}
    refute File.dir?(wt.path)
    assert Ledger.spent(ledger) == result.cost_total
  end

  test "clarify escalation: stops at :escalated and keeps the worktree" do
    configure_acp(clarify: @escalate_clarify)
    wt = scaffolded_worktree()

    result = FeatureRunner.run(feature(), worktree: wt, notify: self())

    assert result.status == :escalated
    assert_received {:feature_finished, "001", :escalated, :needs_human}
    assert File.dir?(wt.path)
  end

  test "clarify that only mentions the marker in prose does not escalate" do
    configure_acp(
      clarify:
        "Spec decisive. No `## NEEDS HUMAN` — nothing material left; all edge cases defaulted."
    )

    wt = scaffolded_worktree()

    result = FeatureRunner.run(feature(), worktree: wt, notify: self())

    # Line-anchored heading match: an inline `## NEEDS HUMAN` mention in a
    # negation sentence is not an escalation — the pipeline runs to :done.
    assert result.status == :done
    assert_received {:feature_finished, "001", :done, _}
    refute File.dir?(wt.path)
  end

  test "clarify escalates on a spec-file NEEDS HUMAN even when its response is clean" do
    # A prior phase (specify) leaves an unresolved marker in the spec; the clarify
    # response (default replies) reads clean. The gate must catch the spec-file marker.
    with_marker_hook("/speckit-specify")
    wt = scaffolded_worktree()

    result = FeatureRunner.run(feature(), worktree: wt, notify: self())

    assert result.status == :escalated
    assert_received {:feature_finished, "001", :escalated, :needs_human}
    assert File.dir?(wt.path)
  end

  test "retries a transient phase failure, then runs to :done" do
    # The first session (specify) drops mid-response.
    configure_acp(lead: [dropped_session()])

    wt = scaffolded_worktree()
    result = FeatureRunner.run(feature(), worktree: wt, notify: self())

    # First (specify) call dropped mid-response; the phase was retried and the
    # feature still reached :done. Calls = 1 dropped + 7 phases + 1 describe
    # (019: every run authors a PR description via Describe.run/3 on :done,
    # unconditionally).
    assert result.status == :done
    assert length(FakeAcp.received()) == 9
  end

  test "stacked PR publish :done — describe authors the commit message + PR text" do
    wt = scaffolded_worktree()
    # Give the commit something to include so the authored message actually lands.
    File.write!(Path.join(wt.path, "note.txt"), "generated\n")

    run_key = open_store_run()
    result = FeatureRunner.run(feature(), worktree: wt, notify: self(), run_key: run_key)
    assert result.status == :done

    # Commit message on the branch is the Claude-authored one (not the template).
    {subject, 0} = System.cmd("git", ["-C", wt.repo, "log", "-1", "--format=%s", wt.branch])
    assert subject =~ "feat(001): built core ledger"

    # PR title/body were recorded (018 — replaces `Describe.write_pr/3`) in
    # the same transaction as the feature's terminal status, for the facade
    # to open the PR with.
    {:ok, detail} = Autonomous.Store.run(run_key)
    feature_record = Enum.find(detail.features, &(&1.feature_id == "001"))
    assert %{pr_title: "Add core ledger", pr_body: body} = feature_record.pr_description
    assert body =~ "Summary"
  end

  test "the PR describe session is a recorded :describe attempt with its conversation and no cost entry (040)" do
    wt = scaffolded_worktree()
    File.write!(Path.join(wt.path, "note.txt"), "generated\n")
    run_key = open_store_run()
    root = Path.join(System.tmp_dir!(), "fr_conv_#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf(root) end)

    layout = %Autonomous.Layout{
      worktree_root: root,
      transcript_root: root,
      in_repo_rel: "docs/breakdown"
    }

    result =
      FeatureRunner.run(feature(), worktree: wt, notify: self(), run_key: run_key, layout: layout)

    assert result.status == :done

    {:ok, detail} = Autonomous.Store.run(run_key)
    feature_record = Enum.find(detail.features, &(&1.feature_id == "001"))
    attempts = feature_record.phase_attempts

    assert %{
             ordinal: 1,
             label: "describe",
             outcome: :ok,
             conversations: [%{status: :captured, path: path}]
           } =
             Enum.find(attempts, &(&1.phase == :describe))

    assert File.regular?(Path.join(root, path))

    # Every pipeline session recorded a ref too (the :implement roll-up carries none).
    for a <- attempts, a.phase not in [:describe, :implement] do
      assert [%{status: :captured}] = a.conversations, "#{a.phase} has no conversation"
    end

    # Cost entries never include the describe attempt: run spend is unchanged.
    refute Enum.any?(detail.cost_entries || [], fn c -> match?({_, _, _, :describe, _}, c.id) end)
  end

  test "analyze critical: stops at :halted and keeps the worktree" do
    configure_acp(analyze: analyze_critical())
    wt = scaffolded_worktree()

    result = FeatureRunner.run(feature(), worktree: wt, notify: self(), run_context: loop_off())

    assert result.status == :halted
    assert_received {:feature_finished, "001", :halted, :critical_finding}
    assert File.dir?(wt.path)
  end

  # --- artifact + converge gates: the false-green class ---------------------
  #
  # Regression for a live run against quickpoll: a stale `plan_stack` contradicted
  # the target, so `/speckit-plan` REFUSED and asked which stack to use. In a
  # headless run nobody answers, so plan wrote no plan.md — yet its transcript was
  # a perfectly successful response. tasks/implement then no-opped ("No plan.md
  # yet"), analyze reported the gap as `high`, converge said "Not ready for PR
  # review", and the feature still reached :done and opened a PR for a spec-only
  # branch. Only checking the filesystem catches this.

  @artifact_markers %{
    specify: "/speckit-specify",
    plan: "/speckit-plan",
    tasks: "/speckit-tasks",
    implement: "/speckit-implement"
  }

  # Rules (in phase order, ahead of the standard replies) whose sessions reply without
  # leaving that phase's artifact behind.
  defp writing_all_but_rules(skipped) do
    for phase <- [:specify, :plan, :tasks, :implement], phase in skipped do
      %{
        match: Map.fetch!(@artifact_markers, phase),
        steps: [%{text: "Phase completed."}, %{usage: %{cost: 0.10}}]
      }
    end
  end

  defp fake_writing_all_but(skipped, opts \\ []),
    do: configure_acp(Keyword.put(opts, :rules, writing_all_but_rules(skipped)))

  test "plan that returns success but writes no plan.md fails the feature" do
    fake_writing_all_but([:plan])
    wt = scaffolded_worktree()

    result = FeatureRunner.run(feature(), worktree: wt, notify: self())

    assert result.status == :failed
    # The gate names the file it looked for inside this feature's spec dir,
    # not a cross-feature glob pattern (see SpecDir).
    assert result.reason == {:missing_artifact, :plan, "plan.md"}
    # kept for post-mortem, never removed
    assert File.dir?(wt.path)
  end

  # The live failure this closes: `setup-plan.sh` copies `plan-template.md` into
  # place before the model writes anything, so a plan session that ends its turn
  # early — classically, having dispatched background subagents — leaves a file
  # that satisfies a pure existence check and contains no plan. The run then
  # marched on and the emptiness surfaced from the *tasks* phase refusing to
  # work from it: a true message naming the wrong phase.
  test "plan that leaves the untouched template fails at :plan, never reaching :tasks" do
    template = File.read!(@plan_template)

    # `setup-plan.sh` leaves the template on disk and the plan as a copy of it.
    configure_acp(
      rules: [
        %{
          match: "/speckit-plan",
          steps: [
            %{write_file: %{path: ".specify/templates/plan-template.md", content: template}},
            %{write_file: %{path: "specs/001-core-ledger/plan.md", content: template}},
            %{text: "Phase completed."},
            %{usage: %{cost: 0.10}}
          ]
        }
      ]
    )

    wt = scaffolded_worktree()

    result = FeatureRunner.run(feature(), worktree: wt, notify: self())

    assert result.status == :failed
    assert result.reason == {:missing_artifact, :plan, "plan.md (unfilled template)"}

    # The chain stops at the phase that broke it: the fake writes tasks.md
    # whenever the tasks phase runs, and there is none.
    assert File.regular?(Path.join(wt.path, "specs/001-core-ledger/plan.md"))
    refute File.exists?(Path.join(wt.path, "specs/001-core-ledger/tasks.md"))

    # kept for post-mortem, never removed
    assert File.dir?(wt.path)
  end

  test "tasks that writes no tasks.md fails the feature" do
    fake_writing_all_but([:tasks])
    wt = scaffolded_worktree()

    result = FeatureRunner.run(feature(), worktree: wt, notify: self())

    assert result.status == :failed
    assert result.reason == {:missing_artifact, :tasks, "tasks.md"}
  end

  test "implement that writes only spec files (no code) fails the feature" do
    fake_writing_all_but([:implement])
    wt = scaffolded_worktree()

    result = FeatureRunner.run(feature(), worktree: wt, notify: self())

    assert result.status == :failed
    assert result.reason == {:missing_artifact, :implement, "implementation changes"}
  end

  # ---- empty-checkpoint net (022, US2) --------------------------------------
  #
  # `:specify` has no artifact gate of its own (`@phase_artifacts` names only
  # `:plan`/`:tasks`/`:implement`) — pre-022, a `:specify` phase that reported
  # success while writing nothing silently advanced to `:clarify` with no
  # spec.md anywhere. This is the net's clearest, most direct boundary case:
  # armed, absent at start, and nothing committed.
  test "specify that reports success but writes nothing fails at :specify, never reaches :clarify" do
    fake_writing_all_but([:specify])
    wt = scaffolded_worktree()
    run_key = open_store_run()

    result = FeatureRunner.run(feature(), worktree: wt, notify: self(), run_key: run_key)

    assert result.status == :failed
    assert result.reason == {:empty_checkpoint, :specify}
    assert File.dir?(wt.path)

    {:ok, detail} = Autonomous.Store.run(run_key)
    phases = detail.features |> hd() |> Map.fetch!(:phase_attempts) |> Enum.map(& &1.phase)
    assert :specify in phases
    refute :clarify in phases
  end

  # FR-014a: a resumed `:tasks` re-running over output that already existed
  # may legitimately confirm it and write nothing — its own artifact gate,
  # not this net, is what judges substance. Seeded as part of the worktree's
  # initial commit, so it is genuinely present before `:tasks` starts.
  test "FR-014a: tasks.md already present at start, unchanged tree, still advances past :tasks" do
    fake_writing_all_but([:tasks], analyze: analyze_critical())
    wt = scaffolded_worktree()

    File.mkdir_p!(Path.join(wt.path, "specs/001-core-ledger"))

    File.write!(
      Path.join(wt.path, "specs/001-core-ledger/tasks.md"),
      "# Tasks\n\n- [ ] T001 Do the thing\n"
    )

    git!(wt.path, ["add", "-A"])

    git!(wt.path, [
      "-c",
      "user.name=t",
      "-c",
      "user.email=t@e.com",
      "commit",
      "-q",
      "-m",
      "seed tasks.md"
    ])

    run_key = open_store_run()

    result =
      FeatureRunner.run(feature(),
        start_phase: :tasks,
        worktree: wt,
        notify: self(),
        run_context: loop_off(),
        run_key: run_key
      )

    # Halts at :analyze (the fixture's own scenario), not failed at :tasks —
    # proof :tasks advanced rather than being caught by the empty-checkpoint net.
    assert result.status == :halted

    {:ok, detail} = Autonomous.Store.run(run_key)
    phases = detail.features |> hd() |> Map.fetch!(:phase_attempts) |> Enum.map(& &1.phase)
    assert :tasks in phases
    assert :analyze in phases
  end

  # FR-015: the net names exactly :specify/:plan/:tasks. :clarify carries no
  # artifact requirement at all and never has — an unchanged tree there is
  # unremarkable, not evidence of anything.
  test "FR-015: an unarmed phase (:clarify) with an unchanged tree always advances" do
    configure_acp(analyze: analyze_critical())
    wt = scaffolded_worktree()
    run_key = open_store_run()

    result =
      FeatureRunner.run(feature(),
        start_phase: :clarify,
        worktree: wt,
        notify: self(),
        run_context: loop_off(),
        run_key: run_key
      )

    assert result.status == :halted
    refute result.reason == {:empty_checkpoint, :clarify}

    {:ok, detail} = Autonomous.Store.run(run_key)
    phases = detail.features |> hd() |> Map.fetch!(:phase_attempts) |> Enum.map(& &1.phase)
    assert :clarify in phases
    assert :analyze in phases
  end

  test "converge reporting NOT READY fails the feature instead of reaching :done" do
    configure_acp(
      converge:
        "Branch is spec-only; acceptance criteria not satisfiable.\n\n## CONVERGE: NOT READY"
    )

    wt = scaffolded_worktree()

    result = FeatureRunner.run(feature(), worktree: wt, notify: self())

    assert result.status == :failed
    assert result.reason == :converge_not_ready
    assert File.dir?(wt.path)
  end

  test "analyze high findings escalate for a human" do
    configure_acp(analyze: analyze_high())
    wt = scaffolded_worktree()

    result = FeatureRunner.run(feature(), worktree: wt, notify: self(), run_context: loop_off())

    assert result.status == :escalated
    assert result.reason == :high_findings
    assert File.dir?(wt.path)
  end

  # One knob: the severity threshold decides both when auto-remediation runs
  # and when the gate diverts to a human (amended Constitution Principle V).
  test "threshold :critical lets a High finding advance to implement, not escalate" do
    configure_acp(analyze: analyze_high())
    wt = scaffolded_worktree()

    test_pid = self()
    handler = "gate-threshold-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:speckit, :remediation, :start],
      fn _event, _meas, meta, _ -> send(test_pid, {:attempt, meta}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    result =
      FeatureRunner.run(feature(),
        worktree: wt,
        notify: self(),
        run_context: %RunContext{auto_remediation_threshold: "critical"}
      )

    # High is below the threshold, so nothing is remediated AND the gate does
    # not divert — the feature runs through to the end of the pipeline.
    refute result.status == :escalated
    refute result.reason == :high_findings
    assert result.status == :done
    refute_received {:attempt, _meta}
  end

  test "threshold :critical still halts the feature on a Critical finding" do
    configure_acp(analyze: analyze_critical())
    wt = scaffolded_worktree()

    result =
      FeatureRunner.run(feature(),
        worktree: wt,
        notify: self(),
        run_context: %RunContext{
          auto_remediation: false,
          auto_remediation_threshold: "critical"
        }
      )

    assert result.status == :halted
    assert result.reason == :critical_finding
  end

  # Regression: the failed-remediation path returns the *remediation* agent, so
  # recording it as the `:analyze` attempt overwrote the analyze run at the same
  # attempt_id — the stored analyze row showed the corrective step's outcome,
  # cost and transcript, and analyze's own record was lost.
  test "a failed corrective step does not overwrite the analyze run's own record" do
    # The corrective step's turn fails; analyze itself keeps reporting the High finding.
    configure_acp(
      analyze: analyze_high(),
      rules: [
        %{
          match: "analyze auto-remediation loop",
          steps: [],
          prompt_error: "Corrective step failed: cannot resolve the finding."
        }
      ]
    )

    wt = scaffolded_worktree()
    run_key = open_store_run()

    result = FeatureRunner.run(feature(), worktree: wt, notify: self(), run_key: run_key)

    assert result.status == :failed
    assert result.reason == :remediation_failed

    {:ok, detail} = Autonomous.Store.run(run_key)
    [feature_detail] = detail.features

    analyze = Enum.find(feature_detail.phase_attempts, &(&1.phase == :analyze))
    corrective = Enum.find(feature_detail.phase_attempts, &(&1.phase == :auto_remediation))

    # Both rows exist and each carries its own outcome — analyze succeeded, the
    # corrective step is the thing that errored.
    assert analyze.outcome == :ok
    assert corrective.outcome == :error

    # The analyze row must not have inherited the corrective step's identity.
    assert analyze.label == "analyze-a1"
    refute analyze.ended_at == corrective.ended_at

    # The checkpoint is still written for the boundary, at the analyze phase
    # (FR-012b — auto-remediation is a sub-step, never a pipeline position).
    assert feature_detail.checkpoint.phase == :analyze
    assert feature_detail.checkpoint.status == :failed
    assert feature_detail.checkpoint.reason == :remediation_failed
  end

  test "phase :analyze delegates to AnalyzeRunner — the loop runs below the gate (017)" do
    configure_acp(analyze: analyze_high())
    wt = scaffolded_worktree()

    test_pid = self()
    handler = "delegation-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:speckit, :remediation, :start],
      fn _event, _meas, meta, _ -> send(test_pid, {:attempt, meta}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    run_key = open_store_run()

    # No run_context ⇒ the shipped defaults ⇒ the loop is on. The finding
    # persists, so both attempts are spent and the gate then decides from the
    # final run, with the reason naming exhaustion (FR-006).
    result = FeatureRunner.run(feature(), worktree: wt, notify: self(), run_key: run_key)

    assert result.status == :escalated
    assert result.reason == {:high_findings, :auto_remediation_exhausted}

    assert_received {:attempt, %{phase: :analyze, attempt: 1, limit: 2, threshold: :high}}
    assert_received {:attempt, %{phase: :analyze, attempt: 2, limit: 2}}
    refute_received {:attempt, %{attempt: 3}}

    {:ok, detail} = Autonomous.Store.run(run_key)
    [feature_detail] = detail.features
    assert Enum.map(feature_detail.remediation_attempts, & &1.ordinal) == [1, 2]
    assert Enum.any?(feature_detail.phase_attempts, &(&1.phase == :analyze))
  end

  # ---- feature 021: exhaustion policy :proceed -------------------------------

  test "exhaustion policy :proceed advances past a persistent High finding, annotates the store, and decorates the :done reason" do
    configure_acp(analyze: analyze_high())
    wt = scaffolded_worktree()
    run_key = open_store_run()

    test_pid = self()
    handler = "exhaustion-proceed-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:speckit, :remediation, :start],
      fn _event, _meas, meta, _ -> send(test_pid, {:attempt, meta}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    result =
      FeatureRunner.run(feature(),
        worktree: wt,
        notify: self(),
        run_key: run_key,
        run_context: %RunContext{auto_remediation_exhaustion_policy: "proceed"}
      )

    # Advanced past the gate instead of escalating, and the pipeline finished
    # unattended — no operator input, worktree removed like any other :done.
    assert result.status == :done
    assert result.reason == {:done, :advanced_with_unresolved_findings}
    assert_received {:feature_finished, "001", :done, {:done, :advanced_with_unresolved_findings}}
    refute File.dir?(wt.path)

    # Auto-remediation spent exactly attempt_limit attempts, no more.
    assert_received {:attempt, %{phase: :analyze, attempt: 1, limit: 2, threshold: :high}}
    assert_received {:attempt, %{phase: :analyze, attempt: 2, limit: 2}}
    refute_received {:attempt, %{attempt: 3}}

    {:ok, detail} = Autonomous.Store.run(run_key)
    [feature_detail] = detail.features

    assert %{
             policy: "proceed",
             attempts_used: 2,
             attempt_limit: 2,
             threshold: "high",
             findings: [%{"severity" => "high"} | _]
           } = feature_detail.advanced_with_findings
  end

  # ---- constitution 4.0.0: the policy governs Critical too -------------------

  test "exhaustion policy :proceed advances past a persistent Critical finding and records it as critical" do
    configure_acp(analyze: analyze_critical())
    wt = scaffolded_worktree()
    run_key = open_store_run()

    result =
      FeatureRunner.run(feature(),
        worktree: wt,
        notify: self(),
        run_key: run_key,
        run_context: %RunContext{auto_remediation_exhaustion_policy: "proceed"}
      )

    assert result.status == :done
    assert result.reason == {:done, :advanced_with_unresolved_findings}
    refute File.dir?(wt.path)

    {:ok, detail} = Autonomous.Store.run(run_key)
    [feature_detail] = detail.features

    # `max_severity` is what tells the PR reviewer a constitution violation was
    # advanced past rather than a quality finding.
    assert %{
             policy: "proceed",
             max_severity: "critical",
             attempts_used: 2,
             attempt_limit: 2,
             findings: [%{"severity" => "critical"} | _]
           } = feature_detail.advanced_with_findings
  end

  test "a Critical still halts under the default policy, with the worktree kept" do
    configure_acp(analyze: analyze_critical())
    wt = scaffolded_worktree()
    run_key = open_store_run()

    result = FeatureRunner.run(feature(), worktree: wt, notify: self(), run_key: run_key)

    assert result.status == :halted
    assert result.reason == {:critical_finding, :auto_remediation_exhausted}
    assert File.dir?(wt.path)

    {:ok, detail} = Autonomous.Store.run(run_key)
    [feature_detail] = detail.features
    assert feature_detail.advanced_with_findings == nil
  end

  # The narrowest bound 4.0.0 keeps: `:proceed` alone is not enough — with no
  # loop to exhaust, a Critical halts exactly as it did before the amendment.
  test "exhaustion policy :proceed with auto-remediation disabled still halts a Critical" do
    configure_acp(analyze: analyze_critical())
    wt = scaffolded_worktree()
    run_key = open_store_run()

    result =
      FeatureRunner.run(feature(),
        worktree: wt,
        notify: self(),
        run_key: run_key,
        run_context: %RunContext{
          auto_remediation: false,
          auto_remediation_exhaustion_policy: "proceed"
        }
      )

    assert result.status == :halted
    assert result.reason == :critical_finding
    assert File.dir?(wt.path)

    {:ok, detail} = Autonomous.Store.run(run_key)
    [feature_detail] = detail.features
    assert feature_detail.advanced_with_findings == nil
  end

  test "exhaustion policy :escalate is byte-identical to the pre-021 escalation (SC-002)" do
    configure_acp(analyze: analyze_high())
    wt = scaffolded_worktree()
    run_key = open_store_run()

    result =
      FeatureRunner.run(feature(),
        worktree: wt,
        notify: self(),
        run_key: run_key,
        run_context: %RunContext{auto_remediation_exhaustion_policy: "escalate"}
      )

    assert result.status == :escalated
    assert result.reason == {:high_findings, :auto_remediation_exhausted}
    assert File.dir?(wt.path)

    {:ok, detail} = Autonomous.Store.run(run_key)
    [feature_detail] = detail.features
    assert feature_detail.advanced_with_findings == nil
  end

  test "no exhaustion_policy opt (default :escalate) is byte-identical to the pre-021 escalation (SC-002)" do
    configure_acp(analyze: analyze_high())
    wt = scaffolded_worktree()
    run_key = open_store_run()

    result = FeatureRunner.run(feature(), worktree: wt, notify: self(), run_key: run_key)

    assert result.status == :escalated
    assert result.reason == {:high_findings, :auto_remediation_exhausted}
    assert File.dir?(wt.path)

    {:ok, detail} = Autonomous.Store.run(run_key)
    [feature_detail] = detail.features
    assert feature_detail.advanced_with_findings == nil
  end

  # FR-015: with auto-remediation disabled, the exhaustion policy has no
  # observable effect for either value — there is no loop to exhaust.
  test "exhaustion policy :proceed with auto-remediation disabled has no effect (FR-015)" do
    configure_acp(analyze: analyze_high())
    wt = scaffolded_worktree()
    run_key = open_store_run()

    result =
      FeatureRunner.run(feature(),
        worktree: wt,
        notify: self(),
        run_key: run_key,
        run_context: %RunContext{
          auto_remediation: false,
          auto_remediation_exhaustion_policy: "proceed"
        }
      )

    assert result.status == :escalated
    assert result.reason == :high_findings
    assert File.dir?(wt.path)

    {:ok, detail} = Autonomous.Store.run(run_key)
    [feature_detail] = detail.features
    assert feature_detail.advanced_with_findings == nil
  end

  test "pinning the loop off makes no remediation call and leaves the reason bare (SC-007a)" do
    configure_acp(analyze: analyze_high())
    wt = scaffolded_worktree()

    test_pid = self()
    handler = "delegation-off-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:speckit, :remediation, :start],
      fn _event, _meas, meta, _ -> send(test_pid, {:attempt, meta}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    result = FeatureRunner.run(feature(), worktree: wt, notify: self(), run_context: loop_off())

    assert result.reason == :high_findings
    refute_received {:attempt, _meta}
    refute File.exists?(Path.join(wt.path, ".speckit_logs/05-remediation-a1.md"))
  end

  test "runs without a worktree (dry run in base repo), notify as a function" do
    dry_run_repo()
    me = self()
    notify = fn id, status, reason -> send(me, {:notified, id, status, reason}) end
    result = FeatureRunner.run(feature(), notify: notify)
    assert result.status == :done
    assert_received {:notified, "001", :done, _}
  end

  test "malformed analyze JSON fails the feature at analyze (never a silent pass)" do
    configure_acp(analyze: "No JSON here, just prose — malformed analyze output.")
    dry_run_repo()
    result = FeatureRunner.run(feature(), notify: self())
    assert result.status == :failed
    assert result.reason == {:analyze, :error}
  end

  test "emits phase + terminal telemetry and records per-phase transcripts in the store" do
    configure_acp(clarify: @escalate_clarify)
    wt = scaffolded_worktree()
    run_key = open_store_run()

    test_pid = self()
    handler = "tele-#{System.unique_integer([:positive])}"

    :telemetry.attach_many(
      handler,
      [[:speckit, :phase, :stop], [:speckit, :feature, :terminal]],
      fn event, _meas, meta, _ -> send(test_pid, {:tele, event, meta}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    FeatureRunner.run(feature(), worktree: wt, notify: self(), run_key: run_key)

    assert_received {:tele, [:speckit, :phase, :stop],
                     %{phase: :specify, outcome: :ok, model: "sonnet"}}

    assert_received {:tele, [:speckit, :feature, :terminal], %{status: :escalated}}

    # worktree kept on escalation -> phase attempts + transcripts recorded
    {:ok, detail} = Autonomous.Store.run(run_key)
    [feature_detail] = detail.features
    assert Enum.find(feature_detail.phase_attempts, &(&1.phase == :specify))
    clarify = Enum.find(feature_detail.phase_attempts, &(&1.phase == :clarify))
    assert {:ok, %{body: clarify_body}} = Autonomous.Store.transcript(clarify.attempt_id)
    assert clarify_body =~ "NEEDS HUMAN"
  end

  test "per-phase checkpoint written after each successful phase — overwritten (not appended) as the pipeline advances (018, store-backed)" do
    wt = scaffolded_worktree()
    run_context = %RunContext{}
    run_key = open_store_run()

    test_pid = self()
    handler = "checkpoint-tele-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:speckit, :phase, :start],
      fn _event, _meas, %{phase: phase}, _ ->
        if phase in [:clarify, :plan] do
          send(
            test_pid,
            {:checkpoint_at, phase, Autonomous.Store.checkpoint(run_key, "001")}
          )
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    FeatureRunner.run(feature(),
      worktree: wt,
      notify: self(),
      run_context: run_context,
      run_key: run_key
    )

    assert_received {:checkpoint_at, :clarify, {:ok, record}}
    assert record.last_completed_phase == :specify
    assert record.status == :in_progress

    assert_received {:checkpoint_at, :plan, {:ok, record2}}
    assert record2.last_completed_phase == :clarify
    assert record2.status == :in_progress
  end

  test "the feature_run row reads :running while the feature is in flight, not the status it started from (018, store-backed)" do
    configure_acp(clarify: @escalate_clarify)
    wt = scaffolded_worktree()
    run_key = open_store_run()

    test_pid = self()
    handler = "started-tele-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:speckit, :phase, :start],
      fn _event, _meas, %{phase: phase}, _ ->
        if phase == :specify do
          {:ok, detail} = Autonomous.Store.run(run_key)
          send(test_pid, {:row_at_specify, hd(detail.features)})
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    FeatureRunner.run(feature(), worktree: wt, notify: self(), run_key: run_key)

    assert_received {:row_at_specify, row}
    assert row.status == :running
    assert %DateTime{} = row.started_at

    # …and the terminal write still lands, so the row is only :running while
    # the feature actually is.
    {:ok, detail} = Autonomous.Store.run(run_key)
    assert hd(detail.features).status == :escalated
  end

  @tag :integration
  test "commits the worktree once per phase — a phase-boundary commit exists after each phase that changed something" do
    configure_acp(analyze: analyze_critical())
    wt = scaffolded_worktree()

    FeatureRunner.run(feature(), worktree: wt, notify: self(), run_context: loop_off())

    {log, 0} = System.cmd("git", ["-C", wt.repo, "log", "--format=%s", wt.branch])

    # specify/plan/tasks each write a real artifact (FakeArtifacts), so each
    # gets its own phase-boundary commit. clarify and analyze write nothing in
    # this harness (018: no durable-transcript-file side effect to fall back
    # on) — `Worktree.commit/2` correctly no-ops when there is nothing staged,
    # so neither appears in the log.
    assert log =~ "speckit: 001 checkpoint after specify"
    refute log =~ "speckit: 001 checkpoint after clarify"
    assert log =~ "speckit: 001 checkpoint after plan"
    assert log =~ "speckit: 001 checkpoint after tasks"
    refute log =~ "speckit: 001 checkpoint after analyze"
  end

  @tag :integration
  test "on :done, handle_worktree squashes per-phase commits into exactly one commit since the fork point" do
    wt = scaffolded_worktree()
    {base_sha, 0} = System.cmd("git", ["-C", wt.repo, "rev-parse", "main"])
    base_sha = String.trim(base_sha)

    result = FeatureRunner.run(feature(), worktree: wt, notify: self())
    assert result.status == :done

    {count, 0} =
      System.cmd("git", ["-C", wt.repo, "rev-list", "--count", "#{base_sha}..#{wt.branch}"])

    assert String.trim(count) == "1"

    {log, 0} = System.cmd("git", ["-C", wt.repo, "log", "--format=%s", wt.branch])
    refute log =~ "checkpoint after"
  end

  @tag :integration
  test "on :done, the squash forks from :stack_base, so a stacked feature stays a child of the branch below it" do
    # The stack: main <- feature/000-below <- (this feature). Squashing against
    # Config.pr_base() ("main") instead of the stack base would reset past
    # 000's commit, reparenting this feature onto main and swallowing 000's
    # changes into its own diff — which is what made the stacked PR conflict
    # with the branch it targets.
    wt = scaffolded_worktree(stack_base: "feature/000-below")

    {below_sha, 0} =
      System.cmd("git", ["-C", wt.repo, "rev-parse", "feature/000-below"])

    below_sha = String.trim(below_sha)

    result =
      FeatureRunner.run(feature(),
        worktree: wt,
        notify: self(),
        stack_base: "feature/000-below"
      )

    assert result.status == :done

    # Exactly one commit on top of the branch below — not on top of main.
    {count, 0} =
      System.cmd("git", ["-C", wt.repo, "rev-list", "--count", "#{below_sha}..#{wt.branch}"])

    assert String.trim(count) == "1"

    # …and that commit's parent is the branch below itself.
    {parent, 0} = System.cmd("git", ["-C", wt.repo, "rev-parse", "#{wt.branch}^"])
    assert String.trim(parent) == below_sha

    # The file 000 added is untouched by this feature's diff — it is inherited
    # history, not re-proposed content.
    {diff, 0} =
      System.cmd("git", ["-C", wt.repo, "diff", "--name-only", "#{below_sha}..#{wt.branch}"])

    refute diff =~ "below.txt"
  end

  @tag :integration
  test "on a kept terminal (:escalated), per-phase checkpoint commits remain — squash is not called" do
    configure_acp(clarify: @escalate_clarify)
    wt = scaffolded_worktree()
    {base_sha, 0} = System.cmd("git", ["-C", wt.repo, "rev-parse", "main"])
    base_sha = String.trim(base_sha)

    result = FeatureRunner.run(feature(), worktree: wt, notify: self())
    assert result.status == :escalated

    {count, 0} =
      System.cmd("git", ["-C", wt.repo, "rev-list", "--count", "#{base_sha}..#{wt.branch}"])

    # specify wrote a real artifact and got its own phase-boundary commit;
    # clarify (which escalates) wrote nothing in this harness, so there is
    # exactly one commit — the point of this test is that it is still the
    # per-phase message, not squash's, proving squash was never called for a
    # kept terminal (contrast the :done test above, which asserts the
    # opposite: no "checkpoint after" message survives the squash).
    assert String.trim(count) == "1"

    {log, 0} = System.cmd("git", ["-C", wt.repo, "log", "--format=%s", wt.branch])
    assert log =~ "speckit: 001 checkpoint after specify"
  end

  test "039: large prior spend never halts the feature — it runs to :done" do
    wt = scaffolded_worktree()
    {:ok, ledger} = Ledger.start_link(name: nil)
    Ledger.record(ledger, nil, 10_000.0)

    result = FeatureRunner.run(feature(), worktree: wt, ledger: ledger, notify: self())

    assert result.status == :done
    assert_received {:feature_finished, "001", :done, _}
    assert_in_delta Ledger.spent(ledger), 10_000.0 + result.cost_total, 1.0e-6
  end

  test "branch drift (027, US2): a session that leaves the orchestrator's branch fails, keeps the worktree, and writes no further git state" do
    wt = scaffolded_worktree()

    # The session's own effect — exactly what the mod-player incident's target-side hook
    # did mid-`specify`: it moved HEAD off the branch the orchestrator expects.
    configure_acp(
      rules: [
        %{
          match: "/speckit-specify",
          steps: turn("done", [%{shell: ["git", "checkout", "-b", "other"]}])
        }
      ]
    )

    {branch_before, 0} = System.cmd("git", ["-C", wt.repo, "rev-parse", wt.branch])

    result = FeatureRunner.run(feature(), worktree: wt, notify: self())

    assert result.status == :failed
    assert {:branch_drift, :specify, %{expected: expected, observed: "other"}} = result.reason
    assert expected == wt.branch
    assert_received {:feature_finished, "001", :failed, {:branch_drift, :specify, _}}

    # Worktree kept for post-mortem, never removed.
    assert File.dir?(wt.path)

    # No git write followed the drift: the orchestrator's own branch is
    # exactly where it started...
    {branch_after, 0} = System.cmd("git", ["-C", wt.repo, "rev-parse", wt.branch])
    assert branch_after == branch_before

    # ...and the stray branch got no commit either.
    {stray_after, 0} = System.cmd("git", ["-C", wt.path, "rev-parse", "other"])
    assert stray_after == branch_before
  end

  # 026 US3: `Workers.drain_requested?/0` is read directly from a public
  # named ETS table (Workers owns it, `:public`) — the same predicate a real
  # phase/chunk/remediation boundary consults, forced true for `self()` here
  # without spinning up a real registered worker.
  defp request_drain_for(pid) do
    :ets.insert(Autonomous.Workers.DrainRequests, {pid, DateTime.utc_now()})
    on_exit(fn -> :ets.delete(Autonomous.Workers.DrainRequests, pid) end)
  end

  test "a drain request halts as :superseded at a phase boundary — boundary checkpoint written, terminal/escalation/notify skipped, feature row stays :running, worktree kept+committed (026 US3)" do
    wt = scaffolded_worktree()
    run_key = open_store_run()
    test_pid = self()

    terminal_handler = "tele-terminal-#{System.unique_integer([:positive])}"
    drained_handler = "tele-drained-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      terminal_handler,
      [:speckit, :feature, :terminal],
      fn event, meas, meta, _ -> send(test_pid, {:tele, event, meas, meta}) end,
      nil
    )

    :telemetry.attach(
      drained_handler,
      [:speckit, :feature, :drained],
      fn event, meas, meta, _ -> send(test_pid, {:tele, event, meas, meta}) end,
      nil
    )

    on_exit(fn ->
      :telemetry.detach(terminal_handler)
      :telemetry.detach(drained_handler)
    end)

    request_drain_for(self())

    result =
      FeatureRunner.run(feature(),
        worktree: wt,
        notify: self(),
        run_context: loop_off(),
        run_key: run_key
      )

    assert result.status == :halted
    assert result.reason == :superseded

    refute_received {:feature_finished, "001", _status, _reason}
    refute_received {:tele, [:speckit, :feature, :terminal], _meas, _meta}
    assert_received {:tele, [:speckit, :feature, :drained], _meas, %{feature_id: "001"}}

    {:ok, detail} = Autonomous.Store.run(run_key)
    feature_record = Enum.find(detail.features, &(&1.feature_id == "001"))

    # The row stays :running (never marked terminal) — supersession, not this
    # runner, is what later marks it :ended_by_supersession.
    assert feature_record.status == :running
    assert feature_record.terminal_reason == nil
    assert feature_record.escalations == []

    # The boundary's own checkpoint (attempt + `{:cont, next}`) was recorded
    # before the drained exit, exactly as the Independent Test requires — a
    # resumed feature restarts here, not from scratch.
    assert %{status: :in_progress, last_completed_phase: :specify} = feature_record.checkpoint

    # Worktree kept + committed, same as any other non-:done exit — the
    # per-phase boundary commit already captured everything, so
    # `handle_worktree/5`'s own commit is a clean no-op rather than a second
    # commit; what matters is nothing is left dangling uncommitted.
    assert File.dir?(wt.path)
    {status, 0} = System.cmd("git", ["-C", wt.path, "status", "--porcelain"])
    assert status == ""

    {log, 0} = System.cmd("git", ["-C", wt.repo, "log", "--format=%s", wt.branch])
    assert log =~ "speckit: 001 checkpoint after specify"
  end

  # 069: every retry is a session start, so a drain replaces it with a superseded halt.
  describe "drain on a retry (069)" do
    test "a phase whose transient retry the drain suppressed checkpoints at that phase; a resume re-runs it" do
      configure_acp(lead: [dropped_session()])
      wt = scaffolded_worktree()
      run_key = open_store_run()
      request_drain_for(self())

      result =
        FeatureRunner.run(feature(),
          worktree: wt,
          notify: self(),
          run_context: loop_off(),
          run_key: run_key
        )

      assert result.status == :halted
      assert result.reason == :superseded
      assert [_one_session] = FakeAcp.prompts()

      {:ok, detail} = Autonomous.Store.run(run_key)
      feature_record = Enum.find(detail.features, &(&1.feature_id == "001"))
      assert %{phase: :specify, status: :halted, reason: :superseded} = feature_record.checkpoint
      assert feature_record.status == :running

      # Resume: no drain, healthy sessions — the interrupted phase runs again.
      :ets.delete(Autonomous.Workers.DrainRequests, self())
      configure_acp()

      resumed =
        FeatureRunner.run(feature(),
          start_phase: :specify,
          worktree: wt,
          notify: self(),
          run_context: loop_off(),
          run_key: run_key
        )

      assert resumed.status != :failed
      assert [first | _] = FakeAcp.prompts()
      assert first =~ "/speckit-specify"
    end

    test "a pre-phase remediation with a drain pending starts no transient retry and no target phase (FR-011)" do
      configure_acp(lead: [dropped_session()])
      wt = scaffolded_worktree()
      request_drain_for(self())

      result =
        FeatureRunner.run(feature(),
          worktree: wt,
          notify: self(),
          run_context: loop_off(),
          remediation_prompt: "Fix the money-type Critical."
        )

      assert result.status == :halted
      assert result.reason == :superseded
      assert [remediation] = FakeAcp.prompts()
      assert remediation =~ "Remediation for feature"
    end

    test "a pre-phase remediation that succeeds under a drain still starts no target phase" do
      wt = scaffolded_worktree()
      request_drain_for(self())

      result =
        FeatureRunner.run(feature(),
          worktree: wt,
          notify: self(),
          run_context: loop_off(),
          remediation_prompt: "Fix the money-type Critical."
        )

      assert result.status == :halted
      assert result.reason == :superseded
      assert [_remediation] = FakeAcp.prompts()
    end
  end

  test "start_phase: :plan resumes mid-pipeline, skipping specify/clarify" do
    # :halt keeps the worktree (analyze critical -> :halted); :done removes it
    # entirely, which would defeat this assertion regardless of start phase.
    configure_acp(analyze: analyze_critical())
    wt = scaffolded_worktree()
    run_key = open_store_run()

    result =
      FeatureRunner.run(feature(),
        start_phase: :plan,
        worktree: wt,
        notify: self(),
        run_context: loop_off(),
        run_key: run_key
      )

    assert result.status == :halted

    {:ok, detail} = Autonomous.Store.run(run_key)
    phases = detail.features |> hd() |> Map.fetch!(:phase_attempts) |> Enum.map(& &1.phase)
    assert :plan in phases
    refute :specify in phases
    refute :clarify in phases
  end

  test "no start_phase: begins at :specify, step 1 (explicit no-regression)" do
    # :halt keeps the worktree (analyze critical -> :halted) so the recorded
    # attempt survives for inspection.
    configure_acp(analyze: analyze_critical())
    wt = scaffolded_worktree()
    run_key = open_store_run()

    test_pid = self()
    handler = "tele-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:speckit, :phase, :stop],
      fn event, _meas, meta, _ -> send(test_pid, {:tele, event, meta}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    FeatureRunner.run(feature(),
      worktree: wt,
      notify: self(),
      run_context: loop_off(),
      run_key: run_key
    )

    assert_received {:tele, [:speckit, :phase, :stop], %{phase: :specify, step: 1}}

    {:ok, detail} = Autonomous.Store.run(run_key)
    specify = detail.features |> hd() |> Map.fetch!(:phase_attempts) |> hd()
    assert specify.phase == :specify
    assert specify.step == 1
  end

  test "start_phase: :plan begins at step 3, matching its pipeline position" do
    wt = scaffolded_worktree()

    test_pid = self()
    handler = "tele-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:speckit, :phase, :stop],
      fn event, _meas, meta, _ -> send(test_pid, {:tele, event, meta}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    FeatureRunner.run(feature(), start_phase: :plan, worktree: wt, notify: self())

    assert_received {:tele, [:speckit, :phase, :stop], %{phase: :plan, step: 3}}
  end

  test "a session past its deadline is cut cleanly and marks the feature :failed" do
    # Regression for mod-player 003: the old guard was an outer call timeout
    # that abandoned the session — the CLI ran on as an orphan for an hour.
    # The deadline now lives inside the action (`PhaseSession`), shuts the
    # transport down through `terminate/2`, and folds to a visible reason.
    FakeAcp.configure(FakeAcp.scenario(:stall))
    dry_run_repo()

    result = FeatureRunner.run(feature(), phase_timeout: 200, notify: self())

    assert result.status == :failed
    assert_received {:feature_finished, "001", :failed, _}
  end

  test "resume_phase stays fixed at the anchor phase as phase advances" do
    # Drives the agent directly (bypassing FeatureRunner.run/2's opaque
    # synchronous loop) so state can be inspected between phase.run calls.
    {:ok, pid} =
      AgentServer.start_link(
        agent: FeatureAgent,
        id: "resume-anchor-#{System.unique_integer([:positive])}",
        register_global: false
      )

    {:ok, agent} =
      AgentServer.call(
        pid,
        Signal.new!(
          "feature.init",
          %{feature: feature(), phase: :plan, resume_prompt: "pick up at plan"},
          source: "/test"
        ),
        5_000
      )

    assert agent.state.resume_phase == :plan
    assert agent.state.resume_prompt == "pick up at plan"

    {:ok, _agent} =
      AgentServer.call(pid, Signal.new!("phase.run", %{phase: :plan}, source: "/test"), 5_000)

    {:ok, agent} =
      AgentServer.call(pid, Signal.new!("phase.run", %{phase: :tasks}, source: "/test"), 5_000)

    assert agent.state.phase == :tasks
    assert agent.state.resume_phase == :plan

    GenServer.stop(pid, :normal)
  end

  # --- pre-phase remediation (feature 013) -----------------------------------

  describe "pre-phase remediation" do
    test "runs exactly once, before the target phase, which then observes the remediated artifacts" do
      wt = scaffolded_worktree()

      configure_acp(
        analyze: analyze_critical(),
        rules: [
          %{
            match: "Remediation for feature",
            steps: [%{write_file: %{path: "REMEDIATED.marker", content: "fixed\n"}}]
          }
        ]
      )

      test_pid = self()
      handler = "remediation-order-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        handler,
        [:speckit, :phase, :start],
        fn _event, _meas, %{phase: phase}, _ -> send(test_pid, {:phase_start, phase}) end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      run_key = open_store_run()

      result =
        FeatureRunner.run(feature(),
          worktree: wt,
          notify: self(),
          remediation_prompt: "Fix the money-type Critical.",
          run_context: loop_off(),
          run_key: run_key
        )

      assert result.status == :halted

      # remediation started (and thus completed) before the target phase
      assert_received {:phase_start, :remediation}
      assert_received {:phase_start, :specify}

      {:ok, detail} = Autonomous.Store.run(run_key)
      phases = detail.features |> hd() |> Map.fetch!(:phase_attempts) |> Enum.map(& &1.phase)
      assert :remediation in phases
      assert :specify in phases

      # the marker remediation wrote is still there — the target phase (and
      # every phase after it) ran against the artifacts remediation left
      assert File.exists?(Path.join(wt.path, "REMEDIATED.marker"))
    end

    test "a transient remediation failure is auto-retried and the resume proceeds" do
      # The first session is the remediation: it drops mid-response.
      configure_acp(lead: [dropped_session()])

      wt = scaffolded_worktree()

      result =
        FeatureRunner.run(feature(),
          worktree: wt,
          notify: self(),
          remediation_prompt: "Fix the money-type Critical."
        )

      # First remediation call dropped mid-response; retried once, then the
      # whole pipeline still reaches :done.
      assert result.status == :done
      assert Enum.count(FakeAcp.prompts(), &(&1 =~ "Remediation for feature")) == 2
    end

    test "a genuine remediation failure stops the resume before the target phase runs" do
      configure_acp(
        rules: [
          %{
            match: "Remediation for feature",
            steps: [],
            prompt_error: "Remediation failed: unresolvable conflict in plan.md."
          }
        ]
      )

      wt = scaffolded_worktree()

      result =
        FeatureRunner.run(feature(),
          worktree: wt,
          notify: self(),
          remediation_prompt: "Fix the money-type Critical."
        )

      assert result.status == :failed
      assert result.reason == :remediation_failed
      assert_received {:feature_finished, "001", :failed, :remediation_failed}
      # worktree kept for post-mortem, never removed
      assert File.dir?(wt.path)
      # the target phase (specify) never ran
      refute File.exists?(Path.join(wt.path, ".speckit_logs/01-specify.md"))
    end

    test "a remediation session that names a missing dependency escalates, not :remediation_failed (063)" do
      with_marker_hook("Remediation for feature")
      wt = scaffolded_worktree()

      result =
        FeatureRunner.run(feature(),
          worktree: wt,
          notify: self(),
          remediation_prompt: "Fix the money-type Critical."
        )

      reason = {:needs_human, {:missing_dependencies, ["libpq-dev"]}}
      assert result.status == :escalated
      assert result.reason == reason
      assert_received {:feature_finished, "001", :escalated, ^reason}
      assert File.dir?(wt.path)
      # the target phase never ran
      refute File.exists?(Path.join(wt.path, ".speckit_logs/01-specify.md"))
    end

    test "an absent, blank, or whitespace-only remediation_prompt runs no remediation step (FR-004/SC-002)" do
      for prompt <- [nil, "", "   \n\t "] do
        wt = scaffolded_worktree()
        {:ok, ledger} = Ledger.start_link(name: nil)

        test_pid = self()
        handler = "no-remediation-tele-#{System.unique_integer([:positive])}"

        :telemetry.attach(
          handler,
          [:speckit, :phase, :start],
          fn _event, _meas, %{phase: phase}, _ -> send(test_pid, {:phase_start, phase}) end,
          nil
        )

        result =
          FeatureRunner.run(feature(),
            worktree: wt,
            ledger: ledger,
            notify: self(),
            remediation_prompt: prompt
          )

        :telemetry.detach(handler)

        assert result.status == :done
        refute_received {:phase_start, :remediation}
        refute File.exists?(Path.join(wt.path, ".speckit_logs/00-remediation.md"))
        assert Ledger.spent(ledger) == result.cost_total
      end
    end
  end

  # --- pre-phase remediation is scoped to this one resume (feature 013, US3) -

  test "a remediation step at one target phase never re-fires as the pipeline advances to a later phase" do
    # :happy (default) scenario clears the analyze gate, so the pipeline keeps
    # advancing past :analyze into :implement and beyond — proving remediation
    # ran exactly once, before :analyze only, and never again for any
    # subsequent phase (FR-005/SC-003).
    wt = scaffolded_worktree()

    test_pid = self()
    handler = "remediation-scope-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:speckit, :phase, :start],
      fn _event, _meas, %{phase: phase}, _ -> send(test_pid, {:phase_start, phase}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    result =
      FeatureRunner.run(feature(),
        start_phase: :analyze,
        worktree: wt,
        notify: self(),
        remediation_prompt: "Fix the money-type Critical."
      )

    assert result.status == :done

    starts = collect_phase_starts([])
    assert Enum.count(starts, &(&1 == :remediation)) == 1

    # remediation precedes only the target phase (:analyze) — first in the
    # recorded order, immediately followed by :analyze, and does not recur
    # before :implement or any phase after it
    assert starts == [:remediation, :analyze, :implement, :converge]
  end

  defp collect_phase_starts(acc) do
    receive do
      {:phase_start, phase} -> collect_phase_starts([phase | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
