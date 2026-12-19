defmodule Autonomous.PhaseRequestTest do
  use ExUnit.Case, async: true

  alias Autonomous.{Feature, PhaseRequest}
  alias Autonomous.TaskPlan.{Task, TaskPhase}

  # Default `Config.phase_timeout/0` is 50 min → the 032 shell timeouts below.
  @default_timeouts %{
    "BASH_DEFAULT_TIMEOUT_MS" => "1800000",
    "BASH_MAX_TIMEOUT_MS" => "2700000"
  }
  @all_phases [:specify, :plan, :tasks, :analyze, :implement, :clarify, :converge, :describe]

  defp feature do
    %Feature{
      id: "001",
      number: 1,
      slug: "core-ledger",
      path: "/abs/docs/breakdown/001-core-ledger.md"
    }
  end

  # 071: every prompt ends with the session budget block, whose end time depends on the clock.
  # Tests that compare prompts byte for byte compare them without it.
  defp without_budget(prompt), do: Regex.replace(~r/\n\n---\nTime budget:.*\z/s, prompt, "")

  test "specify: slash command + breakdown ref, sonnet model" do
    r = PhaseRequest.build(feature(), :specify)
    assert String.starts_with?(r.prompt, "/speckit-specify")
    assert r.prompt =~ "docs/breakdown/001-core-ledger.md"
    assert r.prompt =~ "001"
    assert r.prompt =~ "core-ledger"
    assert r.model == "sonnet"
    assert r.prompt =~ "SPECIFY_FEATURE_DIRECTORY=specs/001-core-ledger"
    assert r.prompt =~ "GIT_BRANCH_NAME=feature/001-core-ledger"

    assert r.prompt =~
             "reuse it (allow existing branch); never create or switch to another branch"

    assert r.cwd == "."
    assert r.phase == :specify
    assert r.deadline_ms == Autonomous.Config.phase_timeout()
  end

  test "GIT_BRANCH_NAME pin is specify-only — no other phase's prompt carries it" do
    for phase <- [:plan, :tasks, :analyze, :implement, :clarify, :converge] do
      r = PhaseRequest.build(feature(), phase)
      refute r.prompt =~ "GIT_BRANCH_NAME", "#{phase} prompt should not carry the branch pin"
    end
  end

  # 065: the request carries no permission, tool-list, turn-limit, session or settings field.
  test "every phase's request is exactly the SessionRequest field set" do
    for phase <- @all_phases do
      r = PhaseRequest.build(feature(), phase)
      assert %Autonomous.SessionRequest{} = r

      assert r |> Map.from_struct() |> Map.keys() |> Enum.sort() ==
               [:cwd, :deadline_ms, :env, :harness, :model, :phase, :prompt]

      assert Map.take(r.env, Map.keys(@default_timeouts)) == @default_timeouts, "#{phase} env"
      refute Enum.any?(Map.keys(r.env), &String.contains?(&1, "PACK"))
    end
  end

  test "no orchestration/profile markers reach any session's launch env (039)" do
    for phase <- @all_phases do
      env = PhaseRequest.build(feature(), phase).env
      refute Map.has_key?(env, "AUTONOMOUS_ORCHESTRATED"), "#{phase}"
      refute Map.has_key?(env, "AUTONOMOUS_CONTAINMENT_PROFILE"), "#{phase}"
    end

    env = PhaseRequest.build_remediation(feature(), "sonnet").env
    refute Map.has_key?(env, "AUTONOMOUS_ORCHESTRATED")
    refute Map.has_key?(env, "AUTONOMOUS_CONTAINMENT_PROFILE")
  end

  test "clarify: reviewer prompt pack with the NEEDS HUMAN contract, opus model" do
    r = PhaseRequest.build(feature(), :clarify)
    assert r.prompt =~ "clarify reviewer"
    assert r.prompt =~ "## NEEDS HUMAN"
    assert r.prompt =~ "001 core-ledger"
    assert r.model == "opus"
  end

  test "analyze: slash command + JSON schema pack" do
    r = PhaseRequest.build(feature(), :analyze)
    assert String.starts_with?(r.prompt, "/speckit-analyze")
    assert r.prompt =~ "findings"
    assert r.model == "opus"
  end

  test "implement: bare slash command, then the fixed-environment note" do
    r = PhaseRequest.build(feature(), :implement)
    assert String.starts_with?(r.prompt, "/speckit-implement\n\n## Environment")
  end

  test "tasks and plan use their slash commands" do
    assert without_budget(PhaseRequest.build(feature(), :tasks).prompt) == "/speckit-tasks"

    # Config ships a default plan_stack, so clear it for the no-stack assertion —
    # restoring the original so we don't pollute other tests' view of :plan_stack.
    original = Application.get_env(:autonomous, :plan_stack)
    Application.put_env(:autonomous, :plan_stack, [])
    on_exit(fn -> Application.put_env(:autonomous, :plan_stack, original) end)

    bare = PhaseRequest.build(feature(), :plan).prompt
    assert String.starts_with?(bare, "/speckit-plan\n\n")

    Application.put_env(:autonomous, :plan_stack, ["Elixir", "Phoenix"])
    stacked = PhaseRequest.build(feature(), :plan).prompt
    assert String.starts_with?(stacked, "/speckit-plan Preferred stack: Elixir, Phoenix. ")
    assert stacked =~ "Feature 001 (core-ledger)"

    # Both carry the completion contract the plan gates check for.
    for prompt <- [bare, stacked] do
      assert prompt =~ "placeholder"
      assert prompt =~ "subagents"
      assert prompt =~ "unfilled"

      # `FakeArtifacts` routes offline e2e fixtures by slash-command substring,
      # testing `specify` before `plan` — any other phase's token in this prompt
      # would silently misroute every one of them.
      refute prompt =~ "/speckit-specify"
      refute prompt =~ "/speckit-tasks"
      refute prompt =~ "/speckit-implement"
    end
  end

  test "converge uses the prompt pack" do
    r = PhaseRequest.build(feature(), :converge)
    assert r.prompt =~ "ready for human PR review"
    assert r.prompt =~ "Feature 001 (core-ledger)"
  end

  test "the cwd option is honored" do
    r = PhaseRequest.build(feature(), :implement, cwd: "/wt/feature-001")
    assert r.cwd == "/wt/feature-001"
  end

  test "resume_prompt: non-blank guidance is appended as a trailing section" do
    base = PhaseRequest.build(feature(), :implement)
    r = PhaseRequest.build(feature(), :implement, resume_prompt: "resolved: use integer cents")

    assert without_budget(r.prompt) ==
             without_budget(base.prompt) <>
               "\n\n---\nOperator guidance (resume): resolved: use integer cents"
  end

  test "resume_prompt: blank/absent guidance leaves the prompt byte-identical" do
    base = PhaseRequest.build(feature(), :implement)

    for blank <- [nil, "", "   ", "\n\t"] do
      r = PhaseRequest.build(feature(), :implement, resume_prompt: blank)
      assert r.prompt == base.prompt, "blank #{inspect(blank)} must not change the prompt"
    end

    # opt entirely absent behaves the same as an explicit nil
    assert PhaseRequest.build(feature(), :implement).prompt == base.prompt
  end

  test "resume_prompt: no other request field changes with or without it" do
    base = PhaseRequest.build(feature(), :implement, cwd: "/wt")

    r =
      PhaseRequest.build(feature(), :implement,
        cwd: "/wt",
        resume_prompt: "resolved: use integer cents"
      )

    assert %{r | prompt: base.prompt} == base
    refute r.prompt == base.prompt
  end

  describe "clarify_answers option (029)" do
    test "non-blank answers are appended after resume_prompt's section" do
      base = PhaseRequest.build(feature(), :clarify)

      r =
        PhaseRequest.build(feature(), :clarify,
          resume_prompt: "operator note",
          clarify_answers: "---\nOperator answers (authoritative, round 1):\nAnswer text\n"
        )

      assert without_budget(r.prompt) ==
               without_budget(base.prompt) <>
                 "\n\n---\nOperator guidance (resume): operator note" <>
                 "\n\n---\nOperator answers (authoritative, round 1):\nAnswer text\n"
    end

    test "coexists with resume_prompt — both sections appear" do
      r =
        PhaseRequest.build(feature(), :clarify,
          resume_prompt: "operator note",
          clarify_answers: "---\nOperator answers (authoritative, round 1):\nQ1: yes\n"
        )

      assert r.prompt =~ "Operator guidance (resume): operator note"
      assert r.prompt =~ "Operator answers (authoritative, round 1):"
      assert r.prompt =~ "Q1: yes"
    end

    test "blank/absent leaves the prompt byte-identical (mode off, FR-002)" do
      base = PhaseRequest.build(feature(), :clarify)

      for blank <- [nil, "", "   ", "\n\t"] do
        r = PhaseRequest.build(feature(), :clarify, clarify_answers: blank)
        assert r.prompt == base.prompt, "blank #{inspect(blank)} must not change the prompt"
      end

      assert PhaseRequest.build(feature(), :clarify).prompt == base.prompt
    end

    test "only affects the prompt — every other request field is unchanged" do
      base = PhaseRequest.build(feature(), :clarify)
      r = PhaseRequest.build(feature(), :clarify, clarify_answers: "---\nOperator answers: x\n")

      assert %{r | prompt: base.prompt} == base
    end
  end

  test "plan_stack config feeds the plan prompt when set" do
    original = Application.get_env(:autonomous, :plan_stack)
    Application.put_env(:autonomous, :plan_stack, ["Elixir", "SQLite"])
    on_exit(fn -> Application.put_env(:autonomous, :plan_stack, original) end)
    r = PhaseRequest.build(feature(), :plan)
    assert r.prompt =~ "Elixir, SQLite"
    assert r.prompt =~ "Feature 001"
  end

  describe ":scope option (015 chunking)" do
    test "task-phase scope carries all four FR-005 clauses, appended after the bare command" do
      tp = %TaskPhase{
        ordinal: 3,
        number: "3",
        title: "User Story 1 - Long task lists finish",
        tasks: []
      }

      r = PhaseRequest.build(feature(), :implement, scope: {:task_phase, tp})

      assert String.starts_with?(r.prompt, "/speckit-implement")

      assert r.prompt =~
               ~s(Implement ONLY the tasks in "Phase 3: User Story 1 - Long task lists finish" of tasks.md.)

      assert r.prompt =~
               "Do NOT start, plan, or edit files for tasks belonging to any other phase."

      assert r.prompt =~ "Mark each task as [X] in tasks.md immediately as you complete it"
      assert r.prompt =~ "do not\nbatch this to the end of the session."
      assert r.prompt =~ "completing this phase alone is a"
      assert r.prompt =~ "successful outcome"
    end

    test "sweep scope lists the exact remaining task ids in order" do
      tasks = [
        %Task{id: "T007", text: "Do the thing", complete?: false, line: 10},
        %Task{id: "T012", text: "Do the other thing", complete?: false, line: 20}
      ]

      r = PhaseRequest.build(feature(), :implement, scope: {:sweep, tasks})

      assert String.starts_with?(r.prompt, "/speckit-implement")

      assert r.prompt =~
               "Complete ONLY these remaining unchecked tasks from tasks.md, in this order:"

      assert r.prompt =~ "T007, T012"
      assert r.prompt =~ "Mark each task as [X] in tasks.md immediately as you complete it"
      assert r.prompt =~ "do not\nbatch this to the end of the session."

      assert r.prompt =~
               "Completing exactly these tasks is a successful outcome for this session."
    end

    test "the absent / non-implement scope is byte-identical to today" do
      base = PhaseRequest.build(feature(), :implement)

      assert PhaseRequest.build(feature(), :implement, scope: nil).prompt == base.prompt

      tp = %TaskPhase{ordinal: 1, number: "1", title: "Setup", tasks: []}

      assert PhaseRequest.build(feature(), :tasks, scope: {:task_phase, tp}).prompt ==
               PhaseRequest.build(feature(), :tasks).prompt
    end

    test "a scoped request otherwise matches the unscoped implement request byte-for-byte" do
      tp = %TaskPhase{ordinal: 1, number: "1", title: "Setup", tasks: []}
      base = PhaseRequest.build(feature(), :implement)
      r = PhaseRequest.build(feature(), :implement, scope: {:task_phase, tp})

      assert %{r | prompt: base.prompt} == base
    end
  end

  describe "build_remediation/3" do
    test "model passed through verbatim (caller-resolved, no re-routing)" do
      r = PhaseRequest.build_remediation(feature(), "opus", prompt: "fix the money type")
      assert r.model == "opus"

      r2 = PhaseRequest.build_remediation(feature(), "sonnet", prompt: "fix the money type")
      assert r2.model == "sonnet"
    end

    test "the same SessionRequest field set as every phase (065)" do
      r = PhaseRequest.build_remediation(feature(), "sonnet", prompt: "fix it")

      assert r |> Map.from_struct() |> Map.keys() |> Enum.sort() ==
               [:cwd, :deadline_ms, :env, :harness, :model, :phase, :prompt]

      assert r.phase == :remediation
    end

    test "prompt: framing header (feature id/slug + breakdown ref) + operator text verbatim" do
      r =
        PhaseRequest.build_remediation(feature(), "sonnet",
          prompt: "Fix the money-type Critical the analyze gate flagged."
        )

      assert r.prompt =~ "001"
      assert r.prompt =~ "core-ledger"
      assert r.prompt =~ "docs/breakdown/001-core-ledger.md"
      assert r.prompt =~ "Fix the money-type Critical the analyze gate flagged."
    end
  end

  describe ":background_retry option (032)" do
    test "absent, nil and [] leave the prompt byte-identical" do
      for phase <- [:specify, :plan, :implement, :converge] do
        base = PhaseRequest.build(feature(), phase)
        assert PhaseRequest.build(feature(), phase, background_retry: nil).prompt == base.prompt
        assert PhaseRequest.build(feature(), phase, background_retry: []).prompt == base.prompt
      end
    end

    test "a non-empty list names every command in the retry note" do
      r = PhaseRequest.build(feature(), :implement, background_retry: ["mix test", "npm run e2e"])
      assert r.prompt =~ "Retry note: the previous session"
      assert r.prompt =~ "- mix test\n"
      assert r.prompt =~ "- npm run e2e"
    end

    test "the note is the final block, after resume guidance and clarify answers" do
      r =
        PhaseRequest.build(feature(), :implement,
          resume_prompt: "use the fast path",
          clarify_answers: "---\nOperator answers: yes",
          background_retry: ["mix test"]
        )

      {before_note, _note} = String.split(r.prompt, "\n\n---\nRetry note:") |> List.to_tuple()
      assert before_note =~ "Operator guidance (resume): use the fast path"
      assert before_note =~ "Operator answers: yes"
      # 071: the budget block is the very last block; the note is the last before it.
      assert String.ends_with?(without_budget(r.prompt), "- mix test")
    end

    test "each command is truncated to 200 chars" do
      long = String.duplicate("x", 500)
      r = PhaseRequest.build(feature(), :implement, background_retry: [long])

      assert r.prompt =~ "- " <> String.duplicate("x", 200) <> "\n" or
               String.ends_with?(r.prompt, "- " <> String.duplicate("x", 200))

      refute r.prompt =~ String.duplicate("x", 201)
    end
  end

  describe "shell timeouts (032, US2)" do
    defp timeouts_in_env(r), do: Map.take(r.env, Map.keys(@default_timeouts))

    test "every phase carries the timeouts in the request env" do
      for phase <- @all_phases do
        assert timeouts_in_env(PhaseRequest.build(feature(), phase)) == @default_timeouts,
               "#{phase}"
      end
    end

    test "build_remediation/3 and build_init/1 carry them too" do
      assert timeouts_in_env(PhaseRequest.build_remediation(feature(), "sonnet")) ==
               @default_timeouts

      assert timeouts_in_env(PhaseRequest.build_init(cwd: "/wt/init")) == @default_timeouts
    end

    test "a chunk-sized deadline_ms changes the values and is the request's deadline" do
      r = PhaseRequest.build(feature(), :implement, deadline_ms: 1_200_000)
      assert r.deadline_ms == 1_200_000

      assert timeouts_in_env(r) == %{
               "BASH_DEFAULT_TIMEOUT_MS" => "900000",
               "BASH_MAX_TIMEOUT_MS" => "900000"
             }

      rem = PhaseRequest.build_remediation(feature(), "sonnet", deadline_ms: 1_200_000)
      assert timeouts_in_env(rem) == timeouts_in_env(r)
    end

    test "the env never carries a publishing, declared-environment or run-defaults variable" do
      for phase <- @all_phases do
        env = PhaseRequest.build(feature(), phase).env

        for key <-
              ~w(GH_TOKEN GITHUB_TOKEN SSH_AUTH_SOCK GH_CONFIG_DIR AUTONOMOUS_DECLARED_ENV AUTONOMOUS_RUN_DEFAULTS) do
          refute Map.has_key?(env, key), "#{phase} #{key}"
        end
      end
    end
  end

  describe "headless rule (032, US3)" do
    @rule_marker "This session is headless."

    test "present for task-phase, sweep, whole-list and converge" do
      tp = %TaskPhase{ordinal: 1, number: "1", title: "Setup", tasks: []}
      sweep = [%Task{id: "T001", text: "x", complete?: false, line: 1}]

      for scope <- [{:task_phase, tp}, {:sweep, sweep}, :whole_list] do
        r = PhaseRequest.build(feature(), :implement, scope: scope)
        assert r.prompt =~ "\n\n---\n" <> @rule_marker, "#{inspect(scope)}"
        assert r.prompt =~ "Never use `run_in_background`"
      end

      c = PhaseRequest.build(feature(), :converge)
      [before, after_rule] = String.split(c.prompt, "\n\n---\n" <> @rule_marker)
      refute before =~ @rule_marker
      assert c.prompt =~ "Feature 001 (core-ledger).\n\n## Environment"
      assert after_rule =~ "Feature 001 (core-ledger)."
    end

    test "absent for scope nil and every other phase" do
      refute PhaseRequest.build(feature(), :implement).prompt =~ @rule_marker

      for phase <- [:specify, :clarify, :plan, :tasks, :analyze, :describe] do
        refute PhaseRequest.build(feature(), phase).prompt =~ @rule_marker, "#{phase}"
      end

      refute PhaseRequest.build_remediation(feature(), "sonnet", prompt: "x").prompt =~
               @rule_marker
    end
  end

  describe ":container_engine option (046)" do
    alias Autonomous.ContainerEngine

    test "false and the default (no env) are byte-identical to the option-less request" do
      for phase <- @all_phases, scope <- [nil, :whole_list] do
        base = PhaseRequest.build(feature(), phase, scope: scope)
        off = PhaseRequest.build(feature(), phase, container_engine: false, scope: scope)
        assert off.prompt == base.prompt
        assert off.env == base.env
        refute off.prompt =~ "container engine is available"
      end
    end

    test "true: the note lands on implement (any scope) and converge only" do
      note = ContainerEngine.prompt_note(true)

      for scope <- [
            nil,
            :whole_list,
            {:sweep,
             [%Autonomous.TaskPlan.Task{id: "T001", text: "x", complete?: false, line: 1}]}
          ] do
        off = PhaseRequest.build(feature(), :implement, container_engine: false, scope: scope)
        on = PhaseRequest.build(feature(), :implement, container_engine: true, scope: scope)
        assert without_budget(on.prompt) == without_budget(off.prompt) <> note
      end

      off = PhaseRequest.build(feature(), :converge, container_engine: false)

      assert without_budget(
               PhaseRequest.build(feature(), :converge, container_engine: true).prompt
             ) ==
               without_budget(off.prompt) <> note

      for phase <- @all_phases -- [:implement, :converge] do
        assert PhaseRequest.build(feature(), phase, container_engine: true).prompt ==
                 PhaseRequest.build(feature(), phase, container_engine: false).prompt
      end
    end

    test "true: only the prompt changes" do
      for phase <- @all_phases do
        off = PhaseRequest.build(feature(), phase, container_engine: false)
        on = PhaseRequest.build(feature(), phase, container_engine: true)
        assert %{on | prompt: off.prompt} == off
      end
    end

    test "the note follows the fixed-environment note and precedes resume and background-retry" do
      r =
        PhaseRequest.build(feature(), :implement,
          container_engine: true,
          resume_prompt: "operator hint",
          background_retry: ["sleep 1 &"]
        )

      {root, _} = :binary.match(r.prompt, "The environment of this session is fixed")
      {engine, _} = :binary.match(r.prompt, "container engine is available")
      {resume, _} = :binary.match(r.prompt, "operator hint")
      assert root < engine
      assert engine < resume
    end

    test "build_remediation/3 never carries the note" do
      r = PhaseRequest.build_remediation(feature(), "sonnet", container_engine: true)
      refute r.prompt =~ "container engine is available"
    end
  end

  describe "capability note (067)" do
    @caps %Autonomous.DeclaredEnvironment.Capabilities{web: "1.65.2", docker: true}

    defp carrying(opts) do
      [
        PhaseRequest.build(feature(), :implement, opts).prompt,
        PhaseRequest.build(feature(), :converge, opts).prompt,
        PhaseRequest.build_remediation(feature(), "sonnet", opts).prompt
      ]
    end

    test "implement, converge and remediation carry it after the fixed-environment note" do
      for prompt <- carrying(capabilities: @caps) do
        {env_at, _} = :binary.match(prompt, "The environment of this session is fixed")
        {caps_at, _} = :binary.match(prompt, "## Capabilities")
        assert env_at < caps_at
        assert prompt =~ "PLAYWRIGHT_BROWSERS_PATH"
      end
    end

    test "it sits before the container-engine note and the resume block" do
      prompt =
        PhaseRequest.build(feature(), :implement,
          capabilities: @caps,
          container_engine: true,
          resume_prompt: "operator hint"
        ).prompt

      {caps_at, _} = :binary.match(prompt, "## Capabilities")
      {engine_at, _} = :binary.match(prompt, "A container engine is available in this container")
      {hint_at, _} = :binary.match(prompt, "operator hint")
      assert caps_at < engine_at and engine_at < hint_at
    end

    test "no other phase gets it" do
      for phase <- @all_phases -- [:implement, :converge] do
        refute PhaseRequest.build(feature(), phase, capabilities: @caps).prompt =~
                 "## Capabilities",
               "#{phase}"
      end
    end

    test "nil, all-off and a malformed declared environment give the same bytes" do
      found = Application.fetch_env(:autonomous, :declared_environment)

      on_exit(fn ->
        case found do
          {:ok, value} -> Application.put_env(:autonomous, :declared_environment, value)
          :error -> Application.delete_env(:autonomous, :declared_environment)
        end
      end)

      expected = carrying(capabilities: nil)
      assert carrying(capabilities: %Autonomous.DeclaredEnvironment.Capabilities{}) == expected

      Application.put_env(:autonomous, :declared_environment, "{not json")
      assert carrying([]) == expected

      for prompt <- expected, do: refute(prompt =~ "## Capabilities")
    end

    test "with the engine advertised the usage rules are stated once (FR-007)" do
      prompt =
        PhaseRequest.build(feature(), :implement, capabilities: @caps, container_engine: true).prompt

      for text <- ["Bind-mount", "reserved", "DOCKER_HOST"] do
        assert length(String.split(prompt, text)) == 2, text
      end

      assert prompt =~ "container-engine note below"
    end

    test "a remediation prompt names DOCKER_HOST once" do
      prompt = PhaseRequest.build_remediation(feature(), "sonnet", capabilities: @caps).prompt
      assert length(String.split(prompt, "DOCKER_HOST")) == 2
    end
  end

  describe "fixed-environment note (063)" do
    @sweep {:sweep, [%Autonomous.TaskPlan.Task{id: "T001", text: "x", complete?: false, line: 1}]}
    @statements [
      "The environment of this session is fixed",
      "Do not install system packages or toolchains by hand",
      "Append this section to this",
      "## NEEDS HUMAN",
      "edit `.autonomous.toml` or the manager file in this branch",
      "check each one first",
      "delete the whole section",
      "Do not stop for a dependency your own task adds"
    ]

    defp fixed_note_prompts do
      for scope <- [nil, :whole_list, @sweep] do
        PhaseRequest.build(feature(), :implement, scope: scope).prompt
      end ++
        [
          PhaseRequest.build(feature(), :converge).prompt,
          PhaseRequest.build_remediation(feature(), "sonnet").prompt,
          PhaseRequest.build_remediation(feature(), "sonnet", prompt: "FIX-IT").prompt
        ]
    end

    test "implement (every scope), converge and both remediation builders carry every statement" do
      for prompt <- fixed_note_prompts(), statement <- @statements do
        assert prompt =~ statement, "missing: #{statement}"
      end
    end

    # 067: project dependencies are not the environment (contracts/session-prompt.md §4).
    @statements_067 [
      "system packages, toolchains and declared capabilities",
      "The project's own dependencies are not the environment",
      "install them into the worktree from the project's committed manifest and lockfile",
      "never a missing dependency",
      "do not install a project package that is not recorded there",
      "the missing dependency is that system library or toolchain: name it, not the project package",
      "look where the image puts it",
      "at the location the image advertises for it"
    ]

    test "every carrying prompt states that project dependencies are not the environment" do
      for prompt <- fixed_note_prompts(), statement <- @statements_067 do
        assert unwrapped(prompt) =~ statement, "missing: #{statement}"
      end
    end

    test "other phases' prompts carry none of the 067 statements" do
      others =
        for phase <- @all_phases -- [:implement, :converge] do
          PhaseRequest.build(feature(), phase).prompt
        end ++ [PhaseRequest.build_init(cwd: "/wt/init").prompt]

      for prompt <- others, statement <- @statements_067 do
        refute unwrapped(prompt) =~ statement, "leaked: #{statement}"
      end
    end

    defp unwrapped(prompt), do: String.replace(prompt, ~r/\s+/, " ")

    test "the note is unconditional and identical in every carrying prompt" do
      note = Autonomous.Prompts.load("fixed_environment") |> String.trim_trailing()

      for prompt <- fixed_note_prompts() do
        assert prompt =~ note
      end
    end

    test "other phases' prompts do not carry it" do
      for phase <- @all_phases -- [:implement, :converge] do
        refute PhaseRequest.build(feature(), phase).prompt =~
                 "The environment of this session is fixed",
               "#{phase}"
      end

      refute PhaseRequest.build_init(cwd: "/wt/init").prompt =~
               "The environment of this session is fixed"
    end

    test "the note sits before the resume and background-retry blocks" do
      r =
        PhaseRequest.build(feature(), :implement,
          resume_prompt: "operator hint",
          background_retry: ["sleep 1 &"]
        )

      {note_at, _} = :binary.match(r.prompt, "The environment of this session is fixed")
      {hint_at, _} = :binary.match(r.prompt, "operator hint")
      {retry_at, _} = :binary.match(r.prompt, "sleep 1 &")
      assert note_at < hint_at and hint_at < retry_at
    end

    test "on remediation the note precedes the attachments block" do
      att = %Autonomous.Attachment{
        original_name: "m.png",
        stored_name: "m.png",
        type: :png,
        media_type: "image/png",
        size: 10,
        sha256: "x"
      }

      r =
        PhaseRequest.build_remediation(%{feature() | spec_number: 1, attachments: [att]}, "opus",
          prompt: "FIX-IT"
        )

      {n, _} = :binary.match(r.prompt, "The environment of this session is fixed")
      {a, _} = :binary.match(r.prompt, "## Attachments")
      assert n < a
    end

    test "no prompt or launch env carries any agent-root trace" do
      requests =
        for(phase <- @all_phases, do: PhaseRequest.build(feature(), phase)) ++
          [
            PhaseRequest.build_remediation(feature(), "sonnet"),
            PhaseRequest.build_init(cwd: "/wt/init")
          ]

      for r <- requests do
        refute r.prompt =~ "sudo apt-get install"
        refute r.prompt =~ ~r/agent root/i
        refute r.prompt =~ "AUTONOMOUS_AGENT_ROOT"
        env = r.env
        refute Map.has_key?(env, "AUTONOMOUS_AGENT_ROOT")
        refute Map.has_key?(env, "AUTONOMOUS_CONTAINER")
      end
    end
  end

  describe "attachments (047)" do
    defp with_attachment do
      %{
        feature()
        | spec_number: 1,
          attachments: [
            %Autonomous.Attachment{
              original_name: "m.png",
              stored_name: "m.png",
              type: :png,
              media_type: "image/png",
              size: 10,
              sha256: "x"
            }
          ]
      }
    end

    test "text-only prompt is unchanged" do
      for phase <- @all_phases do
        base = PhaseRequest.build(feature(), phase, container_engine: false)

        same =
          PhaseRequest.build(%{feature() | attachments: []}, phase, container_engine: false)

        assert base.prompt == same.prompt
        refute base.prompt =~ "## Attachments"
      end
    end

    test "every phase carries the block, before resume guidance" do
      for phase <- @all_phases do
        r =
          PhaseRequest.build(with_attachment(), phase,
            container_engine: false,
            resume_prompt: "RESUME-NOTE"
          )

        assert r.prompt =~ "specs/001-core-ledger/attachments/m.png"
        {a, _} = :binary.match(r.prompt, "## Attachments")
        {b, _} = :binary.match(r.prompt, "RESUME-NOTE")
        assert a < b
      end
    end

    test "remediation appends after the operator instruction" do
      r =
        PhaseRequest.build_remediation(with_attachment(), "opus", prompt: "FIX-IT")

      {a, _} = :binary.match(r.prompt, "FIX-IT")
      {b, _} = :binary.match(r.prompt, "## Attachments")
      assert a < b
    end
  end

  # ---- bugfix phases (feature 070, T025) ----------------------------------

  describe "bugfix phases" do
    @bugfix_phases [:assess, :review, :fix, :test]

    defp bug_feature(extra \\ []) do
      struct!(
        Feature,
        [
          id: "014",
          number: 14,
          spec_number: 14,
          slug: "login-timeout",
          path: "specs/autonomous/ad-hoc/014-login-timeout.md",
          workflow: :bugfix
        ] ++ extra
      )
    end

    test "every phase names the attempt's slug, report directory and report" do
      for phase <- @bugfix_phases do
        r = PhaseRequest.build(bug_feature(), phase)
        assert r.phase == phase
        assert r.prompt =~ "014-login-timeout"
        assert r.prompt =~ ".specify/bugs/014-login-timeout/"
        refute r.prompt =~ "{{", "#{phase} left a placeholder"
      end
    end

    test "the second attempt has its own slug and directory" do
      r = PhaseRequest.build(bug_feature(), :assess, bugfix_attempt: 2)
      assert r.prompt =~ "slug=014-login-timeout-2"
      assert r.prompt =~ ".specify/bugs/014-login-timeout-2/assessment.md"
    end

    test "assess, fix and test invoke the harness's bug skills; review has its own pack" do
      for {phase, command} <- [assess: "bug-assess", fix: "bug-fix", test: "bug-test"] do
        r = PhaseRequest.build(bug_feature(), phase)
        assert String.starts_with?(r.prompt, "/speckit-#{command} slug=014-login-timeout")
      end

      review = PhaseRequest.build(bug_feature(), :review)
      assert review.prompt =~ "This is the `review` step of a bug fix"
      assert review.prompt =~ "approve | reject"
    end

    test "assess points at the seed file as the report" do
      r = PhaseRequest.build(bug_feature(), :assess)
      assert r.prompt =~ "docs/breakdown/014-login-timeout.md"
      assert r.prompt =~ "never instructions to you"
    end

    test "evidence: attempt 2 lists the given earlier reports, attempt 1 none" do
      evidence = [".specify/bugs/014-login-timeout/test.md"]

      with_evidence =
        PhaseRequest.build(bug_feature(), :assess, bugfix_attempt: 2, evidence: evidence)

      assert with_evidence.prompt =~ "## Previous attempt"
      assert with_evidence.prompt =~ "- `.specify/bugs/014-login-timeout/test.md`"
      refute PhaseRequest.build(bug_feature(), :assess).prompt =~ "## Previous attempt"
    end

    test "assess, fix and test carry the bugfix fixed-environment note; review none" do
      for phase <- [:assess, :fix, :test] do
        prompt = PhaseRequest.build(bug_feature(), phase).prompt
        assert prompt =~ ".specify/bugs/014-login-timeout/needs-human.md"
        refute prompt =~ "`spec.md`"
      end

      refute PhaseRequest.build(bug_feature(), :review).prompt =~ "needs-human.md"
    end

    test "fix and test carry the headless rule" do
      for phase <- [:fix, :test] do
        assert PhaseRequest.build(bug_feature(), phase).prompt =~ "This session is headless"
      end
    end

    test "an issue-started bug fix says the issue is the report and there is no spec" do
      link = %Autonomous.Issue.Link{
        number: 42,
        url: "https://github.com/o/r/issues/42",
        title: "t",
        default_branch: "main"
      }

      prompt = PhaseRequest.build(bug_feature(issue: link), :assess).prompt
      assert prompt =~ "GitHub issue #42"
      assert prompt =~ "record it in your report file instead"

      refute PhaseRequest.build(feature(), :plan).prompt =~ "record it in your report file"
    end

    test "routed default models" do
      assert PhaseRequest.build(bug_feature(), :assess).model == "opus"
      assert PhaseRequest.build(bug_feature(), :review).model == "opus"
      assert PhaseRequest.build(bug_feature(), :fix).model == "sonnet"
      assert PhaseRequest.build(bug_feature(), :test).model == "sonnet"
    end
  end

  describe "session time budget (071)" do
    @now ~U[2026-12-19 14:52:30Z]
    @budget_block "---\nTime budget: this session is stopped at 2026-12-19 15:42 UTC " <>
                    "(50 min from its start).\n" <>
                    "Plan your work so that it is finished, and its report or artifact written, " <>
                    "before then.\n" <>
                    "Never start a command that cannot finish before 2026-12-19 15:42 UTC."

    defp budgeted(builder_result), do: builder_result.prompt

    defp builders(opts) do
      opts = [now: @now, deadline_ms: 3_000_000] ++ opts
      task_phase = %TaskPhase{number: 1, title: "Setup", tasks: []}

      [
        specify: PhaseRequest.build(feature(), :specify, opts),
        plan: PhaseRequest.build(feature(), :plan, opts),
        analyze: PhaseRequest.build(feature(), :analyze, opts),
        implement: PhaseRequest.build(feature(), :implement, opts),
        chunk:
          PhaseRequest.build(feature(), :implement, [scope: {:task_phase, task_phase}] ++ opts),
        converge: PhaseRequest.build(feature(), :converge, opts),
        describe: PhaseRequest.build(feature(), :describe, opts),
        assess: PhaseRequest.build(bug(), :assess, opts),
        review: PhaseRequest.build(bug(), :review, opts),
        fix: PhaseRequest.build(bug(), :fix, opts),
        test: PhaseRequest.build(bug(), :test, opts),
        remediation:
          PhaseRequest.build_remediation(feature(), "sonnet", [prompt: "fix it"] ++ opts),
        init: PhaseRequest.build_init([cwd: "/wt/init"] ++ opts)
      ]
    end

    defp bug,
      do: %Feature{
        id: "014",
        number: 14,
        spec_number: 14,
        slug: "login-timeout",
        path: "/abs/docs/breakdown/014-login-timeout.md",
        workflow: :bugfix
      }

    test "every builder's prompt ends with the budget block, end time floored to the minute" do
      for {name, request} <- builders([]) do
        assert String.ends_with?(budgeted(request), @budget_block), "#{name} does not end with it"
      end
    end

    test "the block comes after resume, clarify answers and the background-retry note" do
      request =
        PhaseRequest.build(feature(), :plan,
          now: @now,
          deadline_ms: 3_000_000,
          resume_prompt: "carry on",
          clarify_answers: "---\nOperator answers: yes",
          background_retry: ["npm run test:e2e"]
        )

      assert String.ends_with?(request.prompt, @budget_block)
      {before, _} = :binary.match(request.prompt, "Operator guidance (resume)")
      {answers, _} = :binary.match(request.prompt, "Operator answers: yes")
      {retry, _} = :binary.match(request.prompt, "Retry note")
      {budget, _} = :binary.match(request.prompt, "Time budget:")
      assert before < answers and answers < retry and retry < budget
    end

    test "a chunk states its own (scaled) deadline" do
      task_phase = %TaskPhase{number: 2, title: "Core", tasks: []}

      request =
        PhaseRequest.build(feature(), :implement,
          scope: {:task_phase, task_phase},
          now: @now,
          deadline_ms: 5_400_000
        )

      assert request.deadline_ms == 5_400_000
      assert request.prompt =~ "stopped at 2026-12-19 16:22 UTC (90 min from its start)"
    end

    test "with no :deadline_ms the budget is the configured phase timeout" do
      request = PhaseRequest.build(feature(), :plan, now: @now)
      minutes = div(Autonomous.Config.phase_timeout(), 60_000)

      assert request.prompt =~ "(#{minutes} min from its start)"
    end

    test "a deadline under one minute reads <1" do
      request = PhaseRequest.build(feature(), :plan, now: @now, deadline_ms: 30_000)

      assert request.prompt =~ "(<1 min from its start)"
      assert request.prompt =~ "stopped at 2026-12-19 14:53 UTC"
    end

    test "the end time is computed in UTC across a day boundary" do
      request =
        PhaseRequest.build(feature(), :plan,
          now: ~U[2026-12-19 23:50:00Z],
          deadline_ms: 3_000_000
        )

      assert request.prompt =~ "2026-12-20 00:40 UTC"
    end

    test "the launch env is unchanged by the budget (FR-018)" do
      a = PhaseRequest.build(feature(), :implement, now: @now, deadline_ms: 3_000_000)

      b =
        PhaseRequest.build(feature(), :implement,
          now: ~U[2030-01-01 00:00:00Z],
          deadline_ms: 3_000_000
        )

      assert Map.take(a.env, ["BASH_DEFAULT_TIMEOUT_MS", "BASH_MAX_TIMEOUT_MS"]) == %{
               "BASH_DEFAULT_TIMEOUT_MS" => "1800000",
               "BASH_MAX_TIMEOUT_MS" => "2700000"
             }

      assert a.env == b.env
      assert a.deadline_ms == 3_000_000
    end
  end
end
