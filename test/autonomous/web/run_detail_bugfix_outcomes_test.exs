defmodule Autonomous.Web.RunDetailBugfixOutcomesTest do
  @moduledoc """
  Feature 072 (T019, US1): why each bugfix attempt ended — on Run Detail, the feature drawer and
  Mission Control, through `BugfixOutcome` only, surviving a store-backed rebuild, and absent
  (byte for byte) when nothing was recorded.
  """
  # Mutates :repo app env and the node-global store.
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Autonomous.{ConsoleHydration, ConsoleReadModel, RepoIdentity}
  alias Autonomous.Store.Writer
  alias Autonomous.Web.FeatureDrawerComponent, as: FeatureDrawer

  @endpoint Autonomous.Web.Endpoint
  @now ~U[2026-12-19 12:00:00Z]

  setup do
    prior_repo = Application.get_env(:autonomous, :repo)

    repo = Path.join(System.tmp_dir!(), "rd_bugfix_repo_#{System.unique_integer([:positive])}")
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

    on_exit(fn ->
      File.rm_rf(repo)

      case prior_repo do
        nil -> Application.delete_env(:autonomous, :repo)
        v -> Application.put_env(:autonomous, :repo, v)
      end
    end)

    {:ok, conn: Phoenix.ConnTest.build_conn(), repo_id: RepoIdentity.partition(repo)}
  end

  defp open(repo_id, workflow \\ :bugfix) do
    {:ok, run_id} =
      Writer.open_run(repo_id, %{
        features: [
          %{
            feature_id: "014",
            slug: "login-timeout",
            path: "specs/014",
            number: 14,
            group: :ad_hoc,
            created_at: nil,
            workflow: workflow
          }
        ],
        settings: %{"bugfix_max_attempts" => 3},
        scope: :ad_hoc,
        layout: %{}
      })

    run_id
  end

  defp record(repo_id, run_id, phase, bugfix_attempt, extras \\ %{}) do
    :ok =
      Writer.record_phase_attempt(
        {repo_id, run_id},
        Map.merge(
          %{
            attempt: %{
              feature_id: "014",
              phase: phase,
              ordinal: bugfix_attempt,
              step: 1,
              label: "#{phase}",
              started_at: DateTime.utc_now(),
              ended_at: DateTime.utc_now(),
              duration_ms: 10,
              outcome: :ok,
              model: "opus",
              cost_usd: 0.1,
              cost_kind: :actual,
              bugfix_attempt: bugfix_attempt
            },
            checkpoint: %{
              phase: :assess,
              last_completed_phase: phase,
              status: :in_progress,
              bugfix_attempt: bugfix_attempt
            }
          },
          extras
        )
      )
  end

  defp outcome(attempt, refix, route, cause),
    do: %{attempt: attempt, refix: refix, route: route, cause: cause, at: @now}

  describe "Run Detail" do
    test "lists each outcome, newest last, in the one wording", %{conn: conn, repo_id: repo_id} do
      run_id = open(repo_id)

      record(repo_id, run_id, :review, 1, %{
        bugfix_outcome: outcome(1, 0, :reassess, {:rejected, "root cause not in cited code"})
      })

      record(repo_id, run_id, :test, 2, %{
        bugfix_outcome: outcome(2, 1, :refix, {:test_only, ["New / updated tests"]})
      })

      {:ok, view, _html} = live(conn, "/runs/#{run_id}")

      assert has_element?(view, "[data-bugfix-outcomes]")

      assert has_element?(
               view,
               ~s(li[data-attempt="1"][data-refix="0"][data-route="reassess"]),
               "attempt 1 ended (reassess): review rejected the assessment: root cause not in cited code"
             )

      assert has_element?(
               view,
               ~s(li[data-attempt="2"][data-refix="1"][data-route="refix"]),
               "attempt 2 re-fix 1: test failure confined to the fix's own tests: New / updated tests"
             )

      html = render(view)
      {first, _} = :binary.match(html, ~s(data-attempt="1" data-refix="0"))
      {second, _} = :binary.match(html, ~s(data-attempt="2" data-refix="1"))
      assert first < second
    end

    test "a v13 record, and a bug fix that ended no attempt, render no outcomes block",
         %{conn: conn, repo_id: repo_id} do
      run_id = open(repo_id)
      record(repo_id, run_id, :assess, 1)

      {:ok, view, _html} = live(conn, "/runs/#{run_id}")

      refute has_element?(view, "[data-bugfix-outcomes]")
      refute render(view) =~ "Earlier attempts"
    end
  end

  describe "verify after merge (072, FR-019)" do
    test "a done feature with the annotation lists each accepted check; status stays done",
         %{conn: conn, repo_id: repo_id} do
      run_id = open(repo_id)

      record(repo_id, run_id, :test, 1, %{
        verify_after_merge: %{
          attempt: 1,
          checks: [
            %{
              check: "CI leg duration under 10 min",
              category: :ci,
              subject: nil,
              reason: "only observable on the CI runner"
            },
            %{
              check: "Migration against a database",
              category: :environment,
              subject: "postgres",
              reason: "needs a database server"
            }
          ],
          at: @now
        }
      })

      {:ok, view, html} = live(conn, "/runs/#{run_id}")

      assert has_element?(view, "[data-verify-after-merge]")
      assert has_element?(view, "[data-verify-check]", "CI leg duration under 10 min")
      assert has_element?(view, "[data-verify-category]", "ci")
      assert has_element?(view, "[data-verify-category]", "environment postgres")
      assert html =~ "only observable on the CI runner"
      assert html =~ "Verify after merge"
    end

    test "no annotation, no block", %{conn: conn, repo_id: repo_id} do
      run_id = open(repo_id)
      record(repo_id, run_id, :test, 1)

      {:ok, view, _html} = live(conn, "/runs/#{run_id}")

      refute has_element?(view, "[data-verify-after-merge]")
    end
  end

  describe "the feature row and drawer" do
    defp hydrated(outcomes) do
      %{
        feature_id: "014",
        status: :running,
        slug: "login-timeout",
        group: :ad_hoc,
        spec_number: 14,
        workflow: :bugfix,
        bugfix_outcomes: outcomes,
        checkpoint: %{phase: :assess, bugfix_attempt: 2, bugfix_refix: nil},
        phase_attempts: [
          %{
            attempt_id: {"repo", "run", "014", :assess, 2},
            feature_id: "014",
            phase: :assess,
            ordinal: 2,
            bugfix_attempt: 2,
            outcome: :ok,
            model: "opus",
            cost_usd: 1.0,
            started_at: nil,
            ended_at: nil
          }
        ]
      }
      |> ConsoleHydration.from_record([], @now)
    end

    test "the drawer shows the latest attempt-ending cause beside attempt k/n" do
      feature =
        hydrated([
          outcome(1, 0, :reassess, {:rejected, "root cause not in cited code"}),
          outcome(1, 1, :refix, {:test_only, ["New / updated tests"]})
        ])

      html =
        render_component(&FeatureDrawer.feature_drawer/1, feature_id: "014", feature: feature)

      assert html =~ "attempt 2/2"
      assert html =~ "data-bugfix-ended"

      assert html =~
               "attempt 1 ended: review rejected the assessment: root cause not in cited code"

      refute html =~ "re-fix 1"
    end

    test "the Mission Control row's position label shares the drawer's wording" do
      html =
        render_component(&Autonomous.Web.CoreComponents.phase_position_label/1,
          phases: %{},
          workflow: :bugfix,
          attempt: 2,
          attempt_limit: 3,
          outcomes: [outcome(1, 0, :reassess, {:test, :partial, ["Regression suite"]})]
        )

      assert html =~ "attempt 2/3"

      assert html =~
               "attempt 1 ended: test result partial (unconfirmed: Regression suite)"

      assert html =~ "cell-truncate"
    end

    test "a re-fix in progress is named beside the attempt; an earlier attempt's is history" do
      in_progress = [outcome(2, 1, :refix, {:test_only, ["New / updated tests"]})]
      earlier = [outcome(1, 1, :refix, {:test_only, ["New / updated tests"]})]

      label = fn outcomes ->
        render_component(&Autonomous.Web.CoreComponents.phase_position_label/1,
          phases: %{},
          workflow: :bugfix,
          attempt: 2,
          attempt_limit: 3,
          outcomes: outcomes
        )
      end

      assert label.(in_progress) =~ "attempt 2/3 · re-fix 1"
      refute label.(earlier) =~ "re-fix"
      refute label.([]) =~ "re-fix"
    end

    test "no outcome, no cause line" do
      html =
        render_component(&FeatureDrawer.feature_drawer/1,
          feature_id: "014",
          feature: hydrated([])
        )

      refute html =~ "data-bugfix-ended"
      assert html =~ "attempt 2/2"
    end

    test "a row recorded before 072 carries no outcome key" do
      row = hydrated(nil)
      refute Map.has_key?(row, :bugfix_outcomes)
    end
  end

  describe "hydration and the live fold" do
    test "a store-backed rebuild carries the recorded outcomes (US1 AS3)", %{repo_id: repo_id} do
      run_id = open(repo_id)

      record(repo_id, run_id, :review, 1, %{
        bugfix_outcome: outcome(1, 0, :reassess, {:rejected, "wrong module"})
      })

      {:ok, detail} = Autonomous.run_detail(run_id)
      [feature] = detail.features

      row = ConsoleHydration.from_record(feature, [], @now)

      assert [%{attempt: 1, route: :reassess, cause: {:rejected, "wrong module"}}] =
               row.bugfix_outcomes
    end

    test "a live outcome event lands on the slice, once, and in the feed" do
      event = fn model ->
        ConsoleReadModel.apply_event(
          model,
          [:speckit, :bugfix, :outcome],
          %{},
          %{feature_id: "014", outcome: outcome(1, 0, :reassess, {:rejected, "no"})}
        )
      end

      model = ConsoleReadModel.new() |> event.() |> event.()

      assert [%{attempt: 1}] = get_in(model, [:features, "014", :bugfix_outcomes])

      assert [%{text: "attempt 1 ended (reassess): review rejected the assessment: no"} | _] =
               model.feed
    end

    test "recorded and live outcomes layer without dropping either" do
      recorded = %{bugfix_outcomes: [outcome(1, 0, :reassess, {:rejected, "a"})]}
      live = %{bugfix_outcomes: [outcome(2, 0, :exhausted, {:rejected, "b"})]}

      assert [%{attempt: 1}, %{attempt: 2}] =
               ConsoleHydration.union_outcomes(recorded.bugfix_outcomes, live.bugfix_outcomes)

      assert ConsoleHydration.union_outcomes(nil, nil) == []
    end
  end
end
