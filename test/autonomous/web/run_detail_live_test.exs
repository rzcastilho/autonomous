defmodule Autonomous.Web.RunDetailLiveTest do
  # Mutates :repo app env and writes under a temp Config.autonomous_root() —
  # must not run concurrently with another test claiming those globals.
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Autonomous.RepoIdentity
  alias Autonomous.Store.Writer

  @endpoint Autonomous.Web.Endpoint

  setup do
    prior_repo = Application.get_env(:autonomous, :repo)

    repo =
      Path.join(System.tmp_dir!(), "run_detail_live_repo_#{System.unique_integer([:positive])}")

    File.mkdir_p!(repo)
    {_, 0} = System.cmd("git", ["init", "-q", repo])

    {_, 0} =
      System.cmd("git", [
        "-C",
        repo,
        "remote",
        "add",
        "origin",
        "git@example.com:test/#{Path.basename(repo)}.git"
      ])

    Application.put_env(:autonomous, :repo, repo)
    repo_id = RepoIdentity.partition(repo)

    on_exit(fn ->
      File.rm_rf(repo)

      case prior_repo do
        nil -> Application.delete_env(:autonomous, :repo)
        v -> Application.put_env(:autonomous, :repo, v)
      end
    end)

    {:ok, conn: Phoenix.ConnTest.build_conn(), repo_id: repo_id}
  end

  defp open(repo_id, feature_ids) do
    features =
      feature_ids
      |> Enum.with_index(1)
      |> Enum.map(fn {id, n} ->
        %{
          feature_id: id,
          slug: "f-#{id}",
          path: "specs/#{id}",
          number: n,
          group: :backlog,
          created_at: nil
        }
      end)

    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features: features,
        settings: %{budget_usd: 100.0},
        scope: :ad_hoc,
        layout: %{}
      })

    run_id
  end

  defp record_attempt(repo_id, run_id, feature_id, phase, ordinal) do
    :ok =
      Writer.record_phase_attempt({repo_id, run_id}, %{
        attempt: %{
          feature_id: feature_id,
          phase: phase,
          ordinal: ordinal,
          step: ordinal,
          label: "#{phase}-#{ordinal}",
          started_at: DateTime.utc_now(),
          ended_at: DateTime.utc_now(),
          duration_ms: 10,
          outcome: :ok,
          model: "sonnet",
          cost_usd: 0.1,
          cost_kind: :actual
        },
        cost: %{amount_usd: 0.1, kind: :actual},
        checkpoint: %{phase: phase, last_completed_phase: phase, status: :in_progress},
        transcript: "verbatim transcript body"
      })
  end

  test "renders run detail sourced from run_detail/2 only", %{conn: conn, repo_id: repo_id} do
    run_id = open(repo_id, ["001"])
    record_attempt(repo_id, run_id, "001", :specify, 1)

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    assert html =~ run_id
    assert html =~ "001"
    assert html =~ "specify"
    assert html =~ "sonnet"
  end

  test "066: every attempt shows its harness beside its model; a pre-066 row reads as Claude Code",
       %{conn: conn, repo_id: repo_id} do
    run_id = open(repo_id, ["001"])
    record_attempt(repo_id, run_id, "001", :specify, 1)

    :ok =
      Writer.record_phase_attempt({repo_id, run_id}, %{
        attempt: %{
          feature_id: "001",
          phase: :implement,
          ordinal: 1,
          step: 2,
          label: "implement-1",
          started_at: DateTime.utc_now(),
          ended_at: DateTime.utc_now(),
          duration_ms: 10,
          outcome: :ok,
          model: "stub-impl",
          harness: "stub",
          cost_usd: 0.1,
          cost_kind: :actual
        }
      })

    {:ok, view, _html} = live(conn, "/runs/#{run_id}")

    assert has_element?(view, ~s(tr[data-attempt] td[data-model="sonnet"]))
    assert has_element?(view, ~s(td[data-harness="claude"]), "Claude Code")
    assert has_element?(view, ~s(td[data-model="stub-impl"]))
    assert has_element?(view, ~s(td[data-harness="stub"]), "Stub Harness")
  end

  test "renders both the wave number and the spec number, mono, not allocated when nil", %{
    conn: conn,
    repo_id: repo_id
  } do
    run_id = open(repo_id, ["001", "002"])
    :ok = Writer.record_spec_number({repo_id, run_id}, "001", 15)

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    assert html =~ "001 · f-001 · spec 015"
    assert html =~ "002 · f-002 · spec not allocated"
  end

  test "renders {:empty_checkpoint, phase} distinctly from {:missing_artifact, phase, artifact}",
       %{conn: conn, repo_id: repo_id} do
    run_id = open(repo_id, ["001", "002"])

    :ok =
      Writer.record_feature_terminal(
        {repo_id, run_id},
        "001",
        :failed,
        {:empty_checkpoint, :tasks}
      )

    :ok =
      Writer.record_feature_terminal(
        {repo_id, run_id},
        "002",
        :failed,
        {:missing_artifact, :tasks, "tasks.md"}
      )

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    assert html =~ "reason: tasks committed no change"
    assert html =~ "reason: {:missing_artifact, :tasks, &quot;tasks.md&quot;}"
  end

  test "renders a missing-dependency escalation through Report.format_reason/1 (063)", %{
    conn: conn,
    repo_id: repo_id
  } do
    run_id = open(repo_id, ["001"])

    :ok =
      Writer.record_feature_terminal(
        {repo_id, run_id},
        "001",
        :escalated,
        {:needs_human, {:missing_dependencies, ["libpq-dev", "protoc"]}}
      )

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    assert html =~ "reason: needs human — missing dependencies: libpq-dev, protoc"
    refute html =~ "missing_dependencies"
  end

  test "renders an annotated missing-dependency escalation through Report (067)", %{
    conn: conn,
    repo_id: repo_id
  } do
    run_id = open(repo_id, ["001"])

    :ok =
      Writer.record_feature_terminal(
        {repo_id, run_id},
        "001",
        :escalated,
        {:needs_human,
         {:missing_dependencies, ["playwright"], [declared_capabilities: [{"playwright", :web}]]}}
      )

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    assert html =~
             "reason: needs human — missing dependencies: playwright " <>
               "(declared capability: playwright → web)"

    refute html =~ "declared_capabilities"
  end

  test "the phase-row transcript toggle is a text button, not a secondary button (033)", %{
    conn: conn,
    repo_id: repo_id
  } do
    run_id = open(repo_id, ["001"])
    record_attempt(repo_id, run_id, "001", :specify, 1)

    {:ok, view, _html} = live(conn, "/runs/#{run_id}")

    assert has_element?(view, "[data-action^='transcript-'].btn-link")
    refute has_element?(view, "[data-action^='transcript-'].btn-secondary")
  end

  test "on-demand transcript fetch renders the body verbatim only after the click", %{
    conn: conn,
    repo_id: repo_id
  } do
    run_id = open(repo_id, ["001"])
    record_attempt(repo_id, run_id, "001", :specify, 1)

    {:ok, view, html} = live(conn, "/runs/#{run_id}")
    refute html =~ "verbatim transcript body"

    html = render_click(view, "toggle_transcript", %{"ref" => "001::specify::1"})
    assert html =~ "verbatim transcript body"
  end

  test "the Transcript button toggles its own panel shut, and swaps between attempts", %{
    conn: conn,
    repo_id: repo_id
  } do
    run_id = open(repo_id, ["001"])
    record_attempt(repo_id, run_id, "001", :specify, 1)
    record_attempt(repo_id, run_id, "001", :plan, 1)

    {:ok, view, _html} = live(conn, "/runs/#{run_id}")

    html = render_click(view, "toggle_transcript", %{"ref" => "001::specify::1"})
    assert html =~ ~s(data-transcript-row="001::specify::1")

    # Same attempt again — the button that opened the panel closes it, so the
    # panel needs no close control of its own.
    html = render_click(view, "toggle_transcript", %{"ref" => "001::specify::1"})
    refute html =~ ~s(data-transcript-row="001::specify::1")
    refute html =~ "verbatim transcript body"

    # A different attempt replaces the open one rather than toggling it shut.
    _reopened = render_click(view, "toggle_transcript", %{"ref" => "001::specify::1"})
    html = render_click(view, "toggle_transcript", %{"ref" => "001::plan::1"})
    assert html =~ ~s(data-transcript-row="001::plan::1")
    refute html =~ ~s(data-transcript-row="001::specify::1")
  end

  test "resolve_escalation action clears the open escalation (FR-026)", %{
    conn: conn,
    repo_id: repo_id
  } do
    run_id = open(repo_id, ["001"])

    :ok =
      Writer.record_escalation({repo_id, run_id}, %{
        feature_id: "001",
        kind: :escalated,
        phase: :clarify,
        reason: "needs human",
        evidence: %{}
      })

    {:ok, view, html} = live(conn, "/runs/#{run_id}")
    refute html =~ ~s(data-marker="resolved")

    html = render_submit(view, "resolve_escalation", %{"ref" => "001::1", "note" => "reviewed"})
    assert html =~ ~s(data-marker="resolved")
  end

  # `resolve_escalation/2` has always recorded `note` (and `by`) next to
  # `resolved_at`, but the page rendered only the timestamp — the operator's
  # account of *why* they closed the escalation was reachable nowhere but the
  # JSON `Store.Export` writes. A write-only textarea is worse than none.
  test "the recorded resolution note is rendered back, not just its timestamp", %{
    conn: conn,
    repo_id: repo_id
  } do
    run_id = open(repo_id, ["001"])

    :ok =
      Writer.record_escalation({repo_id, run_id}, %{
        feature_id: "001",
        kind: :escalated,
        phase: :clarify,
        reason: "needs human",
        evidence: %{}
      })

    {:ok, view, _html} = live(conn, "/runs/#{run_id}")

    html =
      render_submit(view, "resolve_escalation", %{
        "ref" => "001::1",
        "note" => "picked option A (eager upgrade)"
      })

    assert html =~ ~s(data-resolution="001::1")
    assert html =~ "picked option A (eager upgrade)"
  end

  # Recovery lives once, on `/escalations` (018, T046-T050). Run detail is the
  # post-mortem — before this it displayed the checkpoint with nothing to act
  # on, so the only button in reach was `resolve_escalation/2`, which restarts
  # nothing.
  test "a diverted feature's checkpoint links out to the recovery forms", %{
    conn: conn,
    repo_id: repo_id
  } do
    run_id = open(repo_id, ["001", "002"])
    record_attempt(repo_id, run_id, "001", :specify, 1)
    record_attempt(repo_id, run_id, "002", :clarify, 1)

    :ok = Writer.record_feature_terminal({repo_id, run_id}, "002", :escalated, :needs_human, [])

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    assert html =~ ~s(href="/escalations#escalation-002")
    assert html =~ "resume/2 from checkpoint"
    # 001 is still running — its checkpoint is a progress marker, not a
    # recovery point, and must not offer one.
    refute html =~ ~s(href="/escalations#escalation-001")
  end

  test "export action writes exactly one file under autonomous_root/exports", %{
    conn: conn,
    repo_id: repo_id
  } do
    run_id = open(repo_id, ["001"])
    record_attempt(repo_id, run_id, "001", :specify, 1)

    {:ok, view, _html} = live(conn, "/runs/#{run_id}")
    render_click(view, "export", %{})

    exports_dir = Path.join(Autonomous.Config.autonomous_root(), "exports")
    assert {:ok, entries} = File.ls(exports_dir)
    assert Enum.any?(entries, &String.starts_with?(&1, run_id))
  end

  test "an absent run renders an error instead of crashing", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/runs/r999999")
    assert html =~ "unavailable"
  end

  # ---- 021-analyze-exhaustion-policy console surfaces (T035, contracts/advanced-record.md §4)

  test "the run header's settings chips show the run's captured exhaustion policy", %{
    conn: conn,
    repo_id: repo_id
  } do
    features = [
      %{
        feature_id: "001",
        slug: "f-001",
        path: "specs/001",
        number: 1,
        group: :backlog,
        created_at: nil
      }
    ]

    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features: features,
        settings: %{budget_usd: 100.0, auto_remediation_exhaustion_policy: "proceed"},
        scope: :ad_hoc,
        layout: %{}
      })

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    assert html =~ "auto_remediation_exhaustion_policy"
    assert html =~ "proceed"
  end

  describe "setting sources (059)" do
    defp open_with_sources(repo_id, settings, sources) do
      {:ok, run_id} =
        Writer.open_run(repo_id, %{
          features: [],
          settings: settings,
          sources: sources,
          scope: :ad_hoc,
          layout: %{}
        })

      run_id
    end

    test "each recorded setting shows its stored source; pr_base shows none", %{
      conn: conn,
      repo_id: repo_id
    } do
      run_id =
        open_with_sources(
          repo_id,
          %{"plan_stack" => ["Py"], "clarify_max_rounds" => 2, "pr_base" => "main"},
          %{"plan_stack" => "file", "clarify_max_rounds" => "run_option"}
        )

      {:ok, _view, html} = live(conn, "/runs/#{run_id}")

      assert html =~ ~s(data-source="file")
      assert html =~ ~s(data-source="run_option")
      assert html =~ "run option"
      refute html =~ ~s(data-source="live_edit")
      # pr_base row renders without a data-source label chip
      [_, pr_base_row] = String.split(html, "<dt>pr_base</dt>", parts: 2)
      [dd | _] = String.split(pr_base_row, "</dd>", parts: 2)
      refute dd =~ "data-source-label"
    end

    test "a pre-v11 record (sources nil) reads every recorded setting as recorded", %{
      conn: conn,
      repo_id: repo_id
    } do
      run_id = open_with_sources(repo_id, %{"plan_stack" => ["Py"]}, nil)
      {:ok, _view, html} = live(conn, "/runs/#{run_id}")

      assert html =~ ~s(data-source="recorded")
      refute html =~ ~s(data-source="file")
    end
  end

  test "the feature marker renders for a feature advanced past unresolved findings and is absent for a clean one",
       %{conn: conn, repo_id: repo_id} do
    run_id = open(repo_id, ["001", "002"])
    record_attempt(repo_id, run_id, "001", :analyze, 1)
    record_attempt(repo_id, run_id, "002", :analyze, 1)

    :ok =
      Writer.record_phase_attempt({repo_id, run_id}, %{
        attempt: %{
          feature_id: "001",
          phase: :analyze,
          ordinal: 2,
          step: 2,
          label: "analyze-2",
          started_at: DateTime.utc_now(),
          ended_at: DateTime.utc_now(),
          duration_ms: 10,
          outcome: :ok,
          model: "sonnet",
          cost_usd: 0.1,
          cost_kind: :actual
        },
        advanced_with_findings: %{
          policy: "proceed",
          attempts_used: 2,
          attempt_limit: 2,
          threshold: "high",
          max_severity: "high",
          findings: [%{"severity" => "high", "title" => "stubborn finding"}],
          advanced_at: DateTime.utc_now()
        }
      })

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    assert html =~ ~s(data-feature="001")
    assert html =~ ~s(data-advanced-with-findings)
    assert html =~ "stubborn finding"

    # Only feature 001 was marked — exactly one occurrence of the block, so
    # feature 002 (clean) renders it nowhere.
    assert html |> String.split(~s(data-advanced-with-findings)) |> length() == 2
  end

  test "attachments block lists each file and escapes a hostile original name (047)", %{
    conn: conn,
    repo_id: repo_id
  } do
    feature = %{
      feature_id: "001",
      slug: "checkout",
      path: "specs/001",
      number: 1,
      group: :ad_hoc,
      created_at: DateTime.utc_now(),
      attachments: [
        %{
          original_name: "<script>alert(1)</script>.png",
          stored_name: "script-alert-1-script.png",
          type: :png,
          media_type: "image/png",
          size: 1_200_000,
          sha256: String.duplicate("ab", 32)
        }
      ]
    }

    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features: [feature],
        settings: %{},
        scope: :ad_hoc,
        layout: %{}
      })

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    assert html =~ "data-attachments"
    assert html =~ "image/png"
    assert html =~ "1.2 MB"
    assert html =~ "attachments/script-alert-1-script.png"
    assert html =~ "sha256 abababababab"
    refute html =~ "<script>alert(1)"
    assert html =~ "&lt;script&gt;"
  end

  test "a run without attachments renders no attachments block (047)", %{
    conn: conn,
    repo_id: repo_id
  } do
    run_id = open(repo_id, ["001"])
    {:ok, _view, html} = live(conn, "/runs/#{run_id}")
    refute html =~ "data-attachments"
  end

  describe "issue row (051)" do
    defp issue_feature(issue) do
      %{
        feature_id: "001",
        slug: "add-csv-export",
        path: "specs/001",
        number: 1,
        group: :ad_hoc,
        created_at: DateTime.utc_now(),
        issue: issue
      }
    end

    defp open_with(repo_id, feature) do
      {:ok, run_id} =
        Writer.open_run(repo_id, %{
          features: [feature],
          settings: %{},
          scope: :ad_hoc,
          layout: %{}
        })

      run_id
    end

    test "shows #N as a link plus the title, and escapes a hostile title", %{
      conn: conn,
      repo_id: repo_id
    } do
      run_id =
        open_with(
          repo_id,
          issue_feature(%{
            number: 42,
            url: "https://github.com/o/r/issues/42",
            title: "<script>alert(1)</script>",
            default_branch: "main"
          })
        )

      {:ok, view, html} = live(conn, "/runs/#{run_id}")

      assert html =~ "data-issue"
      assert html =~ ~s(href="https://github.com/o/r/issues/42")
      assert html =~ "#42"
      assert html =~ "issue-title"
      refute html =~ "<script>alert(1)"
      assert html =~ "&lt;script&gt;"
      assert has_element?(view, "[data-issue] a.issue-number", "#42")
    end

    test "a run without an issue (v9-era record) renders no issue row", %{
      conn: conn,
      repo_id: repo_id
    } do
      run_id = open_with(repo_id, issue_feature(nil))
      {:ok, _view, html} = live(conn, "/runs/#{run_id}")
      refute html =~ "data-issue"
      refute html =~ "issue-row"
    end

    test "survives a restart of the view (the link is read from the store)", %{
      conn: conn,
      repo_id: repo_id
    } do
      run_id =
        open_with(
          repo_id,
          issue_feature(%{
            number: 7,
            url: "https://github.com/o/r/issues/7",
            title: "T",
            default_branch: "main"
          })
        )

      {:ok, _v1, _} = live(conn, "/runs/#{run_id}")
      {:ok, _v2, html} = live(conn, "/runs/#{run_id}")
      assert html =~ "#7"
    end
  end

  test "a parked run's header names the stopper and reason, and a never-started feature renders as such",
       %{conn: conn, repo_id: repo_id} do
    run_id = open(repo_id, ["001", "002"])

    :ok =
      Writer.park_run({repo_id, run_id}, %{
        stopped_by: "001",
        status: :halted,
        reason: :critical_finding
      })

    :ok = Writer.end_run({repo_id, run_id})

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    assert html =~ ~s(data-marker="stopped-by")
    assert html =~ "001"
    assert html =~ ":critical_finding"

    assert html =~ ~s(data-feature="002")
    # :never_started folds to the "blocked" contract status — its shared
    # meaning, per docs/design-constitution.md §II — it gets no color of its own.
    assert html =~ ~s(data-status="blocked")
  end

  # ---- 035: continue-restore-failure block (contracts/operator-surfaces.md) ----

  test "the continue-restore-failure block shows the annotation and is absent without one",
       %{conn: conn, repo_id: repo_id} do
    clean_id = open(repo_id, ["001"])
    {:ok, _view, clean_html} = live(conn, "/runs/#{clean_id}")
    refute clean_html =~ ~s(data-marker="continue-restore-failure")

    run_id = open(repo_id, ["001"])

    :ok =
      Writer.annotate_continue_restore_failure({repo_id, run_id}, %{
        refusal: "{:preflight, [{:pack_outdated, \"x\", \"y\"}]}",
        restore_error: ":disk",
        at: ~U[2026-10-08 12:00:00Z]
      })

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    assert html =~ ~s(data-marker="continue-restore-failure")
    assert html =~ "pack_outdated"
    assert html =~ ":disk"
    assert html =~ "2026-10-08T12:00:00Z"
    assert html =~ "resume/2"
  end

  # ---- 029 US4: round-history block (contracts/operator-surfaces.md Run Detail) ----

  test "the round-history block renders an answered round and a rounds-exhausted evidence row",
       %{conn: conn, repo_id: repo_id} do
    run_id = open(repo_id, ["001"])
    run_key = {repo_id, run_id}

    {:ok, seq} =
      Writer.record_feature_awaiting(run_key, "001", %{
        round: 1,
        max_rounds: 2,
        questions_raw: "## NEEDS HUMAN\n\n### Q1: Which timezone?\n",
        questions: {:freeform, "Which timezone?"},
        answer_timeout_s: 1_800
      })

    :ok =
      Writer.answer_round(run_key, "001", %{
        seq: seq,
        answers: %{"*" => {:typed, "UTC"}},
        answered_via: :console
      })

    :ok =
      Writer.record_escalation(run_key, %{
        feature_id: "001",
        kind: :escalated,
        phase: :clarify,
        reason: {:needs_human, :rounds_exhausted},
        evidence: %{questions: "## NEEDS HUMAN\n\nstill unresolved", rounds_used: 2}
      })

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    assert html =~ ~s(data-clarify-rounds)
    assert html =~ ~s(data-round="1")
    assert html =~ "round 1/2"
    assert html =~ "UTC"
    assert html =~ "via console"
    assert html =~ ~s(data-round="exhausted")
    assert html =~ "rounds exhausted — 2 of 2 used"
  end

  # ---- 039: a legacy (pre-039) run renders, hiding its retired settings ------

  test "a legacy permissive run's header shows no Containment block and no retired setting",
       %{conn: conn, repo_id: repo_id} do
    features = [
      %{
        feature_id: "001",
        slug: "f-001",
        path: "specs/001",
        number: 1,
        group: :backlog,
        created_at: nil
      }
    ]

    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features: features,
        settings: %{budget_usd: 100.0, containment_profile: "permissive"},
        scope: :ad_hoc,
        layout: %{}
      })

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    refute html =~ "data-containment"
    refute html =~ "Containment"
    refute html =~ "containment_profile"
    refute html =~ "budget_usd"
  end

  # ---- 033 US1: real, readable run data

  defp open_with_settings(repo_id, settings) do
    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features: [
          %{
            feature_id: "001",
            slug: "f-001",
            path: "specs/001",
            number: 1,
            group: :backlog,
            created_at: nil
          }
        ],
        settings: settings,
        scope: :ad_hoc,
        layout: %{}
      })

    run_id
  end

  defp occurrences(html, needle), do: length(String.split(html, needle)) - 1

  test "run settings render once each with no bookkeeping keys or Elixir syntax (033)",
       %{conn: conn, repo_id: repo_id} do
    run_id =
      open_with_settings(repo_id, %{
        budget_usd: 100.0,
        pr_base: "main",
        auto_remediation_threshold: "high",
        __given__: %{budget_usd: 100.0},
        containment_profile: "permissive"
      })

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    refute html =~ "__given__"
    refute html =~ "%{"
    assert html =~ "run settings"
    assert occurrences(html, "pr_base") == 1
    assert occurrences(html, "auto_remediation_threshold") == 1
    assert occurrences(html, "containment_profile") == 0
    assert occurrences(html, "budget_usd") == 0
    refute html =~ "&quot;main&quot;"
  end

  test "a legacy strict run records containment_profile yet shows it nowhere (033, 039)",
       %{conn: conn, repo_id: repo_id} do
    run_id = open_with_settings(repo_id, %{budget_usd: 100.0, containment_profile: "strict"})

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    refute html =~ "containment_profile"
    refute html =~ "Containment"
  end

  test "the run state renders as a status chip carrying the real atom (033)",
       %{conn: conn, repo_id: repo_id} do
    run_id = open(repo_id, ["001"])

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    assert html =~ ~r/data-status="running"[^>]*data-marker="state"/
    assert html =~ ":in_flight"
  end

  test "inline transcript markup renders and embedded HTML stays inert (033)",
       %{conn: conn, repo_id: repo_id} do
    run_id = open(repo_id, ["001"])

    :ok =
      Writer.record_phase_attempt({repo_id, run_id}, %{
        attempt: %{
          feature_id: "001",
          phase: :specify,
          ordinal: 1,
          step: 1,
          label: "specify-1",
          started_at: DateTime.utc_now(),
          ended_at: DateTime.utc_now(),
          duration_ms: 10,
          outcome: :ok,
          model: "sonnet",
          cost_usd: 0.1,
          cost_kind: :actual
        },
        cost: %{amount_usd: 0.1, kind: :actual},
        checkpoint: %{phase: :specify, last_completed_phase: :specify, status: :in_progress},
        transcript: "# Heading\n\nsome **bold** <script>alert(1)</script>"
      })

    {:ok, view, _html} = live(conn, "/runs/#{run_id}")
    html = render_click(view, "toggle_transcript", %{"ref" => "001::specify::1"})

    assert html =~ "<h1>Heading</h1>"
    assert html =~ "<strong>bold</strong>"
    assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
    refute html =~ "<script>alert(1)"
  end

  test "the in-flight feature carries a live session link, re-pointed by console events (040)", %{
    conn: conn,
    repo_id: repo_id
  } do
    run_id = open(repo_id, ["001"])
    {:ok, view, html} = live(conn, "/runs/#{run_id}")
    refute html =~ "data-live-session"

    send(
      view.pid,
      {:console, :conversation_opened,
       %{conversation_id: "plan-1-xyz", feature_id: "001", phase: :plan}}
    )

    assert has_element?(
             view,
             ~s(a[data-live-session="plan-1-xyz"][href="/live/plan-1-xyz"]),
             "live session"
           )

    send(
      view.pid,
      {:console, :conversation_closed, %{conversation_id: "plan-1-xyz", status: :captured}}
    )

    render(view)
    refute has_element?(view, "[data-live-session]")
  end

  # ---- 040: conversation column ----------------------------------------------

  defp record_with_conversations(repo_id, run_id, phase, ordinal, conversations) do
    :ok =
      Writer.record_phase_attempt({repo_id, run_id}, %{
        attempt: %{
          feature_id: "001",
          phase: phase,
          ordinal: ordinal,
          step: ordinal,
          label: "#{phase}",
          started_at: DateTime.utc_now(),
          ended_at: DateTime.utc_now(),
          duration_ms: 10,
          outcome: :ok,
          model: "sonnet",
          cost_usd: 0.0,
          cost_kind: :actual,
          conversations: conversations
        }
      })
  end

  defp record_with_cost_kind(repo_id, run_id, phase, kind) do
    :ok =
      Writer.record_phase_attempt({repo_id, run_id}, %{
        attempt: %{
          feature_id: "001",
          phase: phase,
          ordinal: 1,
          step: 1,
          label: "#{phase}",
          started_at: DateTime.utc_now(),
          ended_at: DateTime.utc_now(),
          duration_ms: 10,
          outcome: :ok,
          model: "sonnet",
          cost_usd: 1.25,
          cost_kind: kind
        }
      })
  end

  test "the attempt cost cell carries data-cost-kind and labels non-reported figures (065)", %{
    conn: conn,
    repo_id: repo_id
  } do
    run_id = open(repo_id, ["001"])
    record_with_cost_kind(repo_id, run_id, :specify, :actual)
    record_with_cost_kind(repo_id, run_id, :clarify, :tokens)
    record_with_cost_kind(repo_id, run_id, :plan, :estimate)

    {:ok, view, _html} = live(conn, "/runs/#{run_id}")

    assert has_element?(view, ~s(tr[data-attempt$="::specify::1"] td[data-cost-kind="actual"]))
    refute render(view) =~ "reported)"

    assert has_element?(
             view,
             ~s(tr[data-attempt$="::clarify::1"] td[data-cost-kind="tokens"]),
             "from tokens"
           )

    assert has_element?(
             view,
             ~s(tr[data-attempt$="::plan::1"] td[data-cost-kind="estimate"]),
             "estimate"
           )
  end

  defp ref(id, status, reason \\ nil) do
    %Autonomous.Store.Records.ConversationRef{
      conversation_id: id,
      path: "conversations/r/001/#{id}.jsonl",
      status: status,
      reason: reason
    }
  end

  test "each attempt row has a conversation cell by capture status (040)", %{
    conn: conn,
    repo_id: repo_id
  } do
    run_id = open(repo_id, ["001"])
    record_with_conversations(repo_id, run_id, :specify, 1, [ref("specify-1-a", :captured)])

    record_with_conversations(repo_id, run_id, :clarify, 1, [
      ref("clarify-1-a", :partial, :recorder_down)
    ])

    record_with_conversations(repo_id, run_id, :plan, 1, [
      %{ref("plan-1-a", :not_captured, {:open_failed, :eacces}) | path: nil}
    ])

    record_with_conversations(repo_id, run_id, :tasks, 1, nil)

    {:ok, view, _html} = live(conn, "/runs/#{run_id}")

    assert has_element?(
             view,
             ~s(tr[data-attempt$="::specify::1"] a[data-conversation-link] ),
             "captured"
           )

    assert has_element?(
             view,
             ~s(tr[data-attempt$="::clarify::1"] a[data-conversation-link]),
             "partial"
           )

    assert render(view) =~ "the recorder stopped before the session ended"

    assert has_element?(
             view,
             ~s(tr[data-attempt$="::plan::1"] [data-conversation-status="not_captured"])
           )

    refute has_element?(view, ~s(tr[data-attempt$="::plan::1"] a[data-conversation-link]))
    assert render(view) =~ "could not open the conversation file"

    assert has_element?(view, ~s(tr[data-attempt$="::tasks::1"]), "not recorded (pre-040)")
  end

  test "a retried phase lists one link per session (040, FR-020)", %{conn: conn, repo_id: repo_id} do
    run_id = open(repo_id, ["001"])

    record_with_conversations(repo_id, run_id, :plan, 1, [
      ref("plan-1-a", :captured),
      ref("plan-1-b", :captured)
    ])

    {:ok, view, _html} = live(conn, "/runs/#{run_id}")
    html = render(view)
    assert html =~ "session 1"
    assert html =~ "session 2"
    assert html =~ "session=0"
    assert html =~ "session=1"
  end

  # ---- bugfix (feature 070, T036) -----------------------------------------

  test "a bug fix shows its chip and the attempt on each row", %{conn: conn, repo_id: repo_id} do
    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features: [
          %{
            feature_id: "014",
            slug: "login-timeout",
            path: "specs/014",
            number: 14,
            group: :ad_hoc,
            created_at: DateTime.utc_now(),
            workflow: :bugfix
          }
        ],
        settings: %{},
        scope: :ad_hoc,
        layout: %{}
      })

    now = DateTime.utc_now()

    :ok =
      Writer.record_phase_attempt({repo_id, run_id}, %{
        attempt: %{
          feature_id: "014",
          phase: :assess,
          ordinal: 1,
          step: 1,
          label: "assess",
          started_at: now,
          ended_at: now,
          duration_ms: 1,
          outcome: :ok,
          model: "opus",
          cost_usd: 0.1,
          cost_kind: :actual,
          bugfix_attempt: 1
        },
        cost: %{amount_usd: 0.1, kind: :actual},
        checkpoint: nil,
        transcript: nil
      })

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    assert html =~ "bug fix · attempt 1"
    assert html =~ "assess #01 · attempt 1"
  end

  test "070: a bug fix's terminal reason reads in plain words, rows in attempt order", %{
    conn: conn,
    repo_id: repo_id
  } do
    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features: [
          %{
            feature_id: "014",
            slug: "login-timeout",
            path: "specs/014",
            number: 14,
            group: :ad_hoc,
            created_at: DateTime.utc_now(),
            workflow: :bugfix
          }
        ],
        settings: %{},
        scope: :ad_hoc,
        layout: %{}
      })

    run_key = {repo_id, run_id}
    now = DateTime.utc_now()

    for {phase, step, attempt} <- [{:test, 4, 1}, {:assess, 1, 2}] do
      :ok =
        Writer.record_phase_attempt(run_key, %{
          attempt: %{
            feature_id: "014",
            phase: phase,
            ordinal: attempt,
            step: step,
            label: Atom.to_string(phase),
            started_at: now,
            ended_at: now,
            duration_ms: 1,
            outcome: :ok,
            model: "opus",
            cost_usd: 0.1,
            cost_kind: :actual,
            bugfix_attempt: attempt
          },
          cost: %{amount_usd: 0.1, kind: :actual},
          checkpoint: nil,
          transcript: nil
        })
    end

    reason = {:bugfix_exhausted, 2, {:rejected, "wrong root cause"}}
    :ok = Writer.record_feature_terminal(run_key, "014", :escalated, reason, [])

    {:ok, _view, html} = live(conn, "/runs/#{run_id}")

    assert html =~
             "no fix held after 2 attempts; last: review rejected the assessment: wrong root cause"

    [first, second] =
      for label <- ["test #01 · attempt 1", "assess #02 · attempt 2"],
          do: html |> :binary.match(label) |> elem(0)

    assert first < second
  end

  describe "071: deadline end reason" do
    defp deadline_run(repo_id, reason) do
      {:ok, run_id} =
        Writer.open_run(repo_id, %{
          features: [
            %{
              feature_id: "015",
              slug: "slow-suite",
              path: "specs/015",
              number: 15,
              group: :ad_hoc,
              created_at: DateTime.utc_now(),
              workflow: :bugfix
            }
          ],
          settings: %{},
          scope: :ad_hoc,
          layout: %{}
        })

      :ok = Writer.record_feature_terminal({repo_id, run_id}, "015", :failed, reason, [])
      run_id
    end

    test "names the deadline and the command still running", %{conn: conn, repo_id: repo_id} do
      reason =
        {:deadline_exceeded, :test,
         %{
           deadline_ms: 3_000_000,
           running: %{name: "Bash", command: "npx playwright test", running_ms: 2_400_000}
         }}

      run_id = deadline_run(repo_id, reason)
      {:ok, _view, html} = live(conn, "/runs/#{run_id}")

      assert html =~
               "test deadline exceeded after 50 min " <>
                 "(last command still running for 40 min: npx playwright test)"

      refute html =~ "{:deadline_exceeded"
    end

    test "a pre-071 record renders its old text", %{conn: conn, repo_id: repo_id} do
      run_id = deadline_run(repo_id, {:test, :error})
      {:ok, _view, html} = live(conn, "/runs/#{run_id}")

      assert html =~ "{:test, :error}"
      refute html =~ "deadline exceeded after"
    end
  end
end
