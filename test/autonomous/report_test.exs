defmodule Autonomous.ReportTest do
  use ExUnit.Case, async: true

  alias Autonomous.Report

  test "format_status/1 renders a table with per-feature rows and totals" do
    snapshot = %{
      per_feature: %{
        "001" => %{status: :running, elapsed_ms: 1500},
        "002" => %{status: :done, elapsed_ms: nil}
      },
      totals: %{running: 1, done: 1},
      spend: 1.5,
      finished?: false
    }

    out = Report.format_status(snapshot)

    assert out =~ "FEATURE"
    assert out =~ "STATUS"
    assert out =~ "001"
    assert out =~ "running"
    assert out =~ "1.5s"
    assert out =~ "done"
    assert out =~ "running=1"
    assert out =~ "spend:  $1.50"
    assert out =~ "state:  running"
  end

  describe "spend line cost kinds (065)" do
    defp spend_line(extra) do
      snapshot =
        Map.merge(
          %{per_feature: %{}, totals: %{}, spend: 12.34, finished?: false},
          extra
        )

      snapshot |> Report.format_status() |> String.split("\n") |> Enum.find(&(&1 =~ "spend:"))
    end

    test "all reported spend renders the plain line, unchanged" do
      assert spend_line(%{spend_kinds: %{actual: 12.34, tokens: 0, estimate: 0}}) ==
               "spend:  $12.34"

      assert spend_line(%{}) == "spend:  $12.34"
    end

    test "estimated and from-tokens shares are listed" do
      line = spend_line(%{spend_kinds: %{actual: 10.0, tokens: 0.5, estimate: 1.2}})
      assert line == "spend:  $12.34 (estimated $1.20, from tokens $0.50)"
    end

    test "only the non-zero shares are listed" do
      assert spend_line(%{spend_kinds: %{actual: 1.0, tokens: 0, estimate: 2.0}}) ==
               "spend:  $12.34 (estimated $2.00)"
    end
  end

  test "format_status/1 shows spend as a plain figure and marks a finished run (039)" do
    snapshot = %{
      per_feature: %{"001" => %{status: :halted, elapsed_ms: 200}},
      totals: %{halted: 1},
      spend: 30_000.0,
      finished?: true
    }

    out = Report.format_status(snapshot)
    assert out =~ "spend:  $30000.00"
    refute out =~ ~r/breaker|budget/i
    assert out =~ "state:  finished"
    assert out =~ "200ms"
  end

  test "format_status/1 never shows a containment line, even for a legacy snapshot (039)" do
    for profile <- ["permissive", "strict", nil] do
      snapshot = %{
        per_feature: %{},
        totals: %{},
        spend: 1.5,
        finished?: false,
        containment_profile: profile
      }

      refute Report.format_status(snapshot) =~ "containment"
    end
  end

  test "format_status/1 shows number and spec_number under distinct labels" do
    snapshot = %{
      per_feature: %{
        "002" => %{status: :done, elapsed_ms: 100, spec_number: 15},
        "001" => %{status: :running, elapsed_ms: 200, spec_number: nil}
      },
      totals: %{running: 1, done: 1},
      spend: 0.0,
      finished?: false
    }

    out = Report.format_status(snapshot)

    assert out =~ "SPEC"
    assert out =~ "015"
    assert out =~ "not allocated"
  end

  describe "conversation capture (040)" do
    test "capture reasons" do
      assert Report.format_reason({:open_failed, :eacces}) =~
               "could not open the conversation file"

      assert Report.format_reason({:open_failed, :eacces}) =~ "permission denied"
      assert Report.format_reason({:open_failed, {:bad_identity, :run_id}}) =~ "invalid run_id"
      assert Report.format_reason({:write_failed, :enospc}) =~ "no space left"
      assert Report.format_reason(:recorder_down) =~ "recorder stopped"
      assert Report.format_reason(:close_timeout) =~ "timed out"
      assert Report.format_reason({:frame_failed, "boom"}) =~ "boom"
    end

    test "outcomes" do
      assert Report.format_outcome(:completed) == "completed"
      assert Report.format_outcome(:deadline_exceeded) == "deadline exceeded"
      assert Report.format_outcome(:exhausted) =~ "turn budget"
      assert Report.format_outcome(:incomplete_session) =~ "outstanding"
      assert Report.format_outcome({:session_died, :start_failed}) =~ "failed to start"
      assert Report.format_outcome({:error, :recorder_down}) =~ "error: the recorder stopped"
    end
  end

  describe "format_reason/1 (029)" do
    test "renders every {:needs_human, sub} variant distinctly" do
      assert Report.format_reason({:needs_human, :rounds_exhausted}) =~ "rounds exhausted"
      assert Report.format_reason({:needs_human, :answer_timeout}) =~ "answer timeout"
      assert Report.format_reason({:needs_human, :breaker}) =~ "breaker"
      assert Report.format_reason({:needs_human, :drained}) =~ "drained"
      assert Report.format_reason({:needs_human, :restart}) =~ "restart"
    end

    test "plain :needs_human (mode off) renders byte-identical to before" do
      assert Report.format_reason(:needs_human) == inspect(:needs_human)
    end

    test "renders a missing-dependency escalation with the names (063)" do
      assert Report.format_reason(
               {:needs_human, {:missing_dependencies, ["libpq-dev", "protoc"]}}
             ) ==
               "needs human — missing dependencies: libpq-dev, protoc"
    end

    test "renders an empty missing-dependency list without a name (063)" do
      assert Report.format_reason({:needs_human, {:missing_dependencies, []}}) ==
               "needs human — see ## NEEDS HUMAN in spec.md"
    end

    test "names each declared capability (067)" do
      assert Report.format_reason(
               {:needs_human,
                {:missing_dependencies, ["playwright", "ffmpeg"],
                 [declared_capabilities: [{"playwright", :web}]]}}
             ) ==
               "needs human — missing dependencies: playwright, ffmpeg " <>
                 "(declared capability: playwright → web)"

      assert Report.format_reason(
               {:needs_human,
                {:missing_dependencies, ["playwright", "docker"],
                 [declared_capabilities: [{"playwright", :web}, {"docker", :docker}]]}}
             ) ==
               "needs human — missing dependencies: playwright, docker " <>
                 "(declared capability: playwright → web, docker → docker)"
    end

    test "an unrelated reason still falls through to inspect/1" do
      assert Report.format_reason({:empty_checkpoint, :plan}) == "plan committed no change"
      assert Report.format_reason(:some_other_reason) == inspect(:some_other_reason)
    end
  end

  test "format_status/1 handles an empty run" do
    out =
      Report.format_status(%{
        per_feature: %{},
        totals: %{},
        spend: 0.0,
        finished?: false
      })

    assert out =~ "FEATURE"
    assert out =~ "(none)"
  end

  # ---- 029 US4: the `awaiting:` line (contracts/facade-api.md Status) --------

  describe "format_reason/1 (032 backgrounded_command)" do
    test "phase atom, single command" do
      assert Report.format_reason({:backgrounded_command, :implement, ["mix test"]}) ==
               "implement ended waiting on backgrounded command: mix test"
    end

    test "truncates the command to 120 chars and counts the rest" do
      long = String.duplicate("x", 300)

      assert Report.format_reason({:backgrounded_command, :plan, [long, "b", "c"]}) ==
               "plan ended waiting on backgrounded command: " <>
                 String.duplicate("x", 120) <> " (+2 more)"
    end

    test "a chunk ref renders its task-phase label" do
      ref = %Autonomous.TaskPhaseRef{ordinal: 3, number: "3", title: "Polish"}

      assert Report.format_reason({:backgrounded_command, ref, ["npm run e2e"]}) ==
               ~s(task-phase 3 "Polish" ended waiting on backgrounded command: npm run e2e)
    end
  end

  describe "format_status/1 awaiting: line" do
    test "shows STATUS awaiting_answers and the round/waited/left line when a feature is waiting" do
      now = DateTime.utc_now()

      snapshot = %{
        per_feature: %{
          "007" => %{status: :awaiting_answers, elapsed_ms: 4_000, spec_number: 7}
        },
        totals: %{awaiting_answers: 1},
        spend: 0.0,
        finished?: false,
        awaiting: %{
          "007" => %{
            round: 1,
            max_rounds: 3,
            started_at: DateTime.add(now, -240, :second),
            deadline_at: DateTime.add(now, 1_620, :second)
          }
        }
      }

      out = Report.format_status(snapshot)

      assert out =~ "awaiting_answers"
      assert out =~ ~r/awaiting: 007 round 1\/3 waited 4m 2[67]m left/
    end

    test "the line is absent when mode is off (no :awaiting key at all — mode-off byte-identical)" do
      out =
        Report.format_status(%{
          per_feature: %{"001" => %{status: :running, elapsed_ms: 100}},
          totals: %{running: 1},
          spend: 0.0,
          finished?: false
        })

      refute out =~ "awaiting:"
    end

    test "the line is absent when :awaiting is present but empty" do
      out =
        Report.format_status(%{
          per_feature: %{},
          totals: %{},
          spend: 0.0,
          finished?: false,
          awaiting: %{}
        })

      refute out =~ "awaiting:"
    end
  end

  # ---- 029 US4: the `clarify:` block (data-model.md Coordinator report) -----

  describe "format_status/1 clarify: line" do
    test "renders a clarify: block only when the report's clarify_rounds is non-empty" do
      out =
        Report.format_status(%{
          per_feature: %{},
          totals: %{},
          spend: 0.0,
          finished?: true,
          report: %{clarify_rounds: %{"007" => [%{round: 1}, %{round: 2}]}}
        })

      assert out =~ "clarify: 007=2"
    end

    test "the clarify: line is absent (not empty) when clarify_rounds is %{} — mode-off byte-identical" do
      out =
        Report.format_status(%{
          per_feature: %{},
          totals: %{},
          spend: 0.0,
          finished?: true,
          report: %{clarify_rounds: %{}}
        })

      refute out =~ "clarify:"
    end

    test "absent entirely when the snapshot carries no :report at all" do
      out =
        Report.format_status(%{
          per_feature: %{},
          totals: %{},
          spend: 0.0,
          finished?: false
        })

      refute out =~ "clarify:"
    end
  end

  describe "harnesses line (066)" do
    defp snapshot(report),
      do: %{per_feature: %{}, totals: %{}, spend: 0.0, finished?: true, report: report}

    test "one line per feature that ran on a non-default harness, in feature order" do
      out =
        Report.format_status(
          snapshot(%{
            harnesses: %{
              "002" => [%{phase: :specify, harness: nil}, %{phase: :implement, harness: "stub"}],
              "001" => [%{phase: :plan, harness: "stub"}]
            }
          })
        )

      assert out =~ "harnesses: 001 plan=stub\nharnesses: 002 specify=claude implement=stub"
    end

    test "absent (not empty) when no feature left the default — the 065 report" do
      with_key = Report.format_status(snapshot(%{harnesses: %{}}))
      without_key = Report.format_status(snapshot(%{}))

      refute with_key =~ "harnesses:"
      assert with_key == without_key
    end
  end

  describe "format_reason/1 (034 session_died)" do
    test "phase atom, start_failed" do
      d = %{kind: :start_failed, excerpt: "Invalid JSON"}

      assert Report.format_reason({:session_died, :specify, d}) ==
               "specify session failed to start: Invalid JSON"
    end

    test "task-phase ref, ended_early" do
      ref = %Autonomous.TaskPhaseRef{ordinal: 3, number: "3", title: "Title"}
      d = %{kind: :ended_early, excerpt: "cli gone"}

      assert Report.format_reason({:session_died, ref, d}) ==
               ~s(task-phase 3 "Title" session ended without a result: cli gone)
    end

    test "remediation attempt" do
      d = %{kind: :start_failed, excerpt: "x"}

      assert Report.format_reason({:session_died, {:remediation, 2}, d}) ==
               "remediation attempt 2 session failed to start: x"
    end

    test "never a raw term" do
      d = %{kind: :start_failed, excerpt: "x"}
      refute Report.format_reason({:session_died, :plan, d}) =~ "%{"
    end
  end

  describe "format_reason/1 (036 untrusted_workspace)" do
    @obs %{
      workspace: "/x/repo",
      kinds: ["permissions.allow", "permissions.additionalDirectories"]
    }

    test "phase atom with path and kinds" do
      assert Report.format_reason({:untrusted_workspace, :plan, @obs}) ==
               "untrusted_workspace in plan — CLI ignored permissions.allow, permissions.additionalDirectories " <>
                 "from the committed pack; workspace /x/repo is not trusted " <>
                 ~S|(projects["/x/repo"].hasTrustDialogAccepted). Trust it, then resume/2.|
    end

    test "empty kinds render (unknown); nil workspace names the missing cwd" do
      out = Report.format_reason({:untrusted_workspace, :plan, %{workspace: nil, kinds: []}})

      assert out =~
               "CLI ignored (unknown) from the committed pack; session had no working directory."
    end

    test "chunk ref and remediation attempt" do
      ref = %Autonomous.TaskPhaseRef{ordinal: 3, number: "3", title: "Title"}

      assert Report.format_reason({:untrusted_workspace, ref, @obs}) =~
               ~s(in task-phase 3 "Title" —)

      assert Report.format_reason({:untrusted_workspace, {:remediation, 2}, @obs}) =~
               "in remediation attempt 2 —"
    end
  end

  describe "format_reason/1 (target-pack refusals from earlier releases)" do
    test "pack_local_tracked names the file and the hint" do
      assert Report.format_reason({:pack_local_tracked, ".claude/settings.local.json", "stop it"}) ==
               ".claude/settings.local.json is tracked: stop it"
    end

    test "invalid_settings says what to do" do
      assert Report.format_reason({:invalid_settings, ".claude/settings.json"}) ==
               ".claude/settings.json is not a JSON object — fix or remove it, commit, and re-run"
    end

    test "pack_supply (older records) wraps the inner refusal" do
      reason = {:pack_supply, {:invalid_settings, ".claude/settings.json"}}

      assert Report.format_reason(reason) ==
               "could not supply the target pack: " <>
                 Report.format_reason({:invalid_settings, ".claude/settings.json"})
    end

    test "pack_outdated renders readably, with no raw term" do
      out = Report.format_reason({:pack_outdated, ".claude/autonomous-pack.json", "do x"})
      assert out == ".claude/autonomous-pack.json: do x"
      refute out =~ "{:"
    end
  end

  describe "attachment reasons (047)" do
    test "one line per refused file, naming the limit" do
      text =
        Report.format_reason(
          {:attachments,
           [
             %{file: "song.mp3", reason: :unsupported_type},
             %{file: "huge.png", reason: {:too_large, 12_000_000, 10_000_000}},
             %{file: "f11.txt", reason: {:too_many_files, 10}},
             %{file: "b.pdf", reason: {:total_too_large, 26_000_000, 25_000_000}},
             %{file: "x.png", reason: :content_mismatch},
             %{file: "gone.png", reason: :not_found}
           ]}
        )

      assert text =~ "song.mp3: unsupported file type"
      assert text =~ "huge.png: 12000000 bytes exceeds the per-file limit of 10000000 bytes"
      assert text =~ "f11.txt: more than 10 files"
      assert text =~ "b.pdf: brings the total to 26000000 bytes, over the limit of 25000000"
      assert text =~ "x.png: content does not match the file extension"
      assert text =~ "gone.png: file not found"
      refute text =~ "%{"
    end

    test "changed attachments and commit failures" do
      assert Report.format_reason({:attachments_changed, ["a.png", "b.pdf"]}) =~
               "attachments changed since the run started: a.png, b.pdf"

      assert Report.format_reason({:attachments, {:git_failed, 128, "boom"}}) =~
               "could not commit the attachments: git exited 128: boom"

      assert Report.format_reason({:attachments, {:write_failed, "a.png", :enospc}}) =~
               "writing a.png failed"
    end
  end

  describe "format_reason/1 — publishing credentials (feature 048)" do
    test "each of the six causes names the gap and the remedy" do
      expected = [
        {:push, :no_agent,
         "push has no credential: no SSH agent forwarded (start an agent and ssh-add a key on the host, or set GH_TOKEN in .env)"},
        {:push, :agent_no_keys,
         "push has no credential: the SSH agent holds no keys (ssh-add on the host, or set GH_TOKEN in .env)"},
        {:push, :agent_unreachable,
         "push has no credential: the SSH agent socket is not reachable (restart the container, or set GH_TOKEN in .env)"},
        {:push, :https_remote_no_token,
         "push has no credential: the pr_remote URL is HTTPS and GH_TOKEN is unset (set GH_TOKEN in .env, or switch the remote to SSH)"},
        {:pr, :no_login,
         "PR creation has no credential: no gh login (gh auth login on the host, or set GH_TOKEN in .env)"},
        {:pr, :keyring_only,
         "PR creation has no credential: the host gh login is in the OS keyring (set GH_TOKEN in .env)"}
      ]

      for {credential, cause, text} <- expected do
        assert Report.format_reason({:publish_credential_missing, credential, cause}) == text
      end
    end

    test "inside a preflight list the problems join" do
      reason =
        {:preflight,
         [
           {:publish_credential_missing, :push, :no_agent},
           {:publish_credential_missing, :pr, :no_login}
         ]}

      text = Report.format_reason(reason)
      assert text =~ "preflight failed: push has no credential"
      assert text =~ "; PR creation has no credential"
    end
  end

  describe "run defaults refusal (feature 059)" do
    test "lists every violation between the refusal line and the fix line" do
      text =
        Report.format_reason(
          {:run_defaults_invalid,
           [
             {"run.analyze.auto_remediation_attempt_limit", 0, "is not an integer from 1 to 5"},
             {"run.models.deploy", "opus", :unknown_key}
           ]}
        )

      assert text ==
               "autonomous: the [run] snapshot from .autonomous.toml is invalid; nothing was started\n" <>
                 "  run.analyze.auto_remediation_attempt_limit: 0 is not an integer from 1 to 5\n" <>
                 "  run.models.deploy: unknown key\n" <>
                 "fix .autonomous.toml and restart the container"
    end
  end

  describe "init reasons (feature 061)" do
    test "worktree add failure names the cause and the next action" do
      assert Report.format_reason({:init_worktree_add, "fatal: 'x' already exists"}) ==
               "could not create the init worktree: fatal: 'x' already exists; " <>
                 "nothing was committed; fix the cause and run init again"
    end

    test "state write failure names the path and the posix reason" do
      assert Report.format_reason({:init_state_write, {"/s/prepare.json", :eacces}}) ==
               "could not write /s/prepare.json: permission denied; " <>
                 "nothing was committed; fix the cause and run init again"
    end

    test "the five refusals each end with the next action" do
      repo = Autonomous.Config.repo() |> Path.expand()
      secs = div(Autonomous.Config.refresh_base_timeout_ms(), 1000)

      assert Report.format_reason({:init_fetch_failed, "origin", "fatal: unable to access"}) ==
               "could not fetch origin within #{secs}s: fatal: unable to access; " <>
                 "check the remote and its credentials, then run init again"

      assert Report.format_reason({:init_base_missing, "origin/main"}) ==
               "origin/main does not exist after the fetch; " <>
                 "push the base branch or set the PR base, then run init again"

      assert Report.format_reason({:init_file_exists, "origin/main"}) ==
               "origin/main already has .autonomous.toml; pull it into #{repo} " <>
                 "and start with: scripts/autonomous console --target #{repo}"

      branch = Report.format_reason({:init_leftover, :branch, "autonomous-init"})

      assert branch =~
               "branch autonomous-init is left from a previous init; review it, or remove it with: " <>
                 "git -C #{repo} worktree remove "

      assert branch =~ " && git -C #{repo} branch -D autonomous-init"

      assert Report.format_reason({:init_leftover, :worktree, "/s/wt/init"}) ==
               "worktree /s/wt/init is left from a previous init; review it, or remove it with: " <>
                 "git -C #{repo} worktree remove /s/wt/init && " <>
                 "git -C #{repo} branch -D autonomous-init"
    end

    test "feature 062 reasons render their contract lines with real identifiers" do
      assert Report.format_reason(
               {:init_publish_credential,
                [
                  {:publish_credential_missing, :push, :no_agent},
                  {:publish_credential_missing, :pr, :no_login}
                ]}
             ) ==
               Report.format_reason({:publish_credential_missing, :push, :no_agent}) <>
                 "\n" <>
                 Report.format_reason({:publish_credential_missing, :pr, :no_login}) <>
                 "\ninit needs both credentials to open its pull request; nothing was started"

      assert Report.format_reason({:init_pr_open, ["https://github.com/o/r/pull/7"]}) ==
               "pull request https://github.com/o/r/pull/7 from autonomous-init is still open; " <>
                 "review or close it, then run init again"

      two = Report.format_reason({:init_pr_open, ["https://x/1", "https://x/2"]})
      assert two =~ "https://x/1" and two =~ "https://x/2" and two =~ "\n"

      assert Report.format_reason({:init_lookup_failed, "origin", :pull_request, "gh: HTTP 401"}) ==
               "could not look up pull requests from autonomous-init on origin: gh: HTTP 401; " <>
                 "check the remote and the gh login, then run init again"

      assert Report.format_reason({:init_lookup_failed, "origin", :remote_branch, "fatal: nope"}) ==
               "could not look up branch autonomous-init on origin: fatal: nope; " <>
                 "check the remote and its credentials, then run init again"

      assert Report.format_reason(
               {:init_leftover, :remote_branch,
                %{ref: "origin/autonomous-init", remote: "origin", repo: "/r", base: "main"}}
             ) ==
               "branch origin/autonomous-init exists with no open pull request; " <>
                 "open one with: cd /r && gh pr create --head autonomous-init --base main --fill, " <>
                 "or delete it with: git -C /r push origin --delete autonomous-init"
    end

    test ":publish_failed keeps its existing wording" do
      reason =
        {:publish_failed, :push_failed,
         %{branch: "autonomous-init", remote: "origin", output: "rejected"}}

      assert Report.format_reason(reason) =~
               "publish_failed :push_failed — git push origin autonomous-init:\nrejected"
    end
  end

  describe "format_reason/1 (071 deadline_exceeded)" do
    @d %{
      deadline_ms: 3_000_000,
      running: %{name: "Bash", command: "npx playwright test", running_ms: 2_400_000}
    }

    test "a phase" do
      assert Report.format_reason({:deadline_exceeded, :test, @d}) ==
               "test deadline exceeded after 50 min " <>
                 "(last command still running for 40 min: npx playwright test)"
    end

    test "a task-phase carries the no-progress streak" do
      ref = %Autonomous.TaskPhaseRef{ordinal: 3, number: "3", title: "Title"}

      assert Report.format_reason({:deadline_exceeded, ref, Map.put(@d, :no_progress, 3)}) ==
               ~s(task-phase 3 "Title" deadline exceeded after 50 min ) <>
                 "(last command still running for 40 min: npx playwright test); " <>
                 "no progress in 3 consecutive sessions"
    end

    test "a remediation attempt with no command known" do
      assert Report.format_reason(
               {:deadline_exceeded, {:remediation, 1}, %{deadline_ms: 600_000, running: nil}}
             ) == "remediation attempt 1 deadline exceeded after 10 min"
    end

    test "never a raw term" do
      refute Report.format_reason({:deadline_exceeded, :plan, @d}) =~ "%{"
    end

    test "the pre-071 reasons render as before" do
      ref = %Autonomous.TaskPhaseRef{ordinal: 3, number: "3", title: "Title"}

      assert Report.format_reason({:stuck_task_phase, ref, 3}) ==
               inspect({:stuck_task_phase, ref, 3})

      assert Report.format_reason({:plan, :error}) == inspect({:plan, :error})
      assert Report.format_reason(:remediation_failed) == inspect(:remediation_failed)
      assert Report.format_reason(:deadline_exceeded) == "deadline exceeded"
    end
  end

  describe "bugfix line with attempt outcomes (072)" do
    defp bugfix_snapshot(bugfix),
      do: %{
        per_feature: %{},
        totals: %{},
        spend: 0.0,
        finished?: true,
        report: %{bugfix: bugfix}
      }

    test "each ended attempt follows the attempt count; an exhausted feature lists every attempt" do
      out =
        Report.format_status(
          bugfix_snapshot(%{
            "014" => %{
              attempts: 2,
              outcomes: [
                %{attempt: 1, refix: 0, route: :reassess, cause: {:rejected, "no"}, at: nil},
                %{
                  attempt: 2,
                  refix: 0,
                  route: :exhausted,
                  cause: {:test, :partial, ["Regression suite"]},
                  at: nil
                }
              ]
            },
            "015" => %{attempts: 1}
          })
        )

      assert out =~
               "bugfix: 014 attempts=2 · attempt 1 ended: review rejected the assessment: no · " <>
                 "attempt 2 ended: test result partial (unconfirmed: Regression suite)"

      assert out =~ "bugfix: 015 attempts=1\n" or String.ends_with?(out, "bugfix: 015 attempts=1")
    end
  end

  describe "verify after merge (072)" do
    test "the terminal reason is a decoration on done" do
      assert Report.format_reason({:done, :verify_after_merge}) == "done — verify after merge"
    end

    test "the bugfix line lists the accepted checks" do
      out =
        Report.format_status(%{
          per_feature: %{},
          totals: %{},
          spend: 0.0,
          finished?: true,
          report: %{
            bugfix: %{
              "016" => %{
                attempts: 1,
                verify_after_merge: %{
                  attempt: 1,
                  checks: [%{check: "CI leg duration under 10 min", category: :ci, reason: "r"}],
                  at: nil
                }
              }
            }
          }
        })

      assert out =~
               "bugfix: 016 attempts=1 · done, verify after merge: CI leg duration under 10 min (ci)"
    end
  end
end
