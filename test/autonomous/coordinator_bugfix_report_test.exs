defmodule Autonomous.CoordinatorBugfixReportTest do
  @moduledoc "Feature 070 (T045): the run report names the attempts of each bug fix."
  # A store-backed Coordinator run needs a real `run_key`.
  use Autonomous.StoreCase, async: false

  alias Autonomous.{Coordinator, Feature, Layout, RepoIdentity, Report}

  @repo "o:coordinator-bugfix-report-test"

  defp feat(id, number, workflow),
    do: %Feature{
      id: id,
      number: number,
      slug: "f#{id}",
      path: "#{id}.md",
      workflow: workflow
    }

  defp open_run(features) do
    repo_id = RepoIdentity.partition(@repo)
    {:ok, layout} = Layout.build(@repo, repo_id, :ad_hoc)

    rows =
      Enum.map(features, fn feature ->
        %{
          feature_id: feature.id,
          slug: feature.slug,
          path: feature.path,
          number: feature.number,
          group: :backlog,
          created_at: nil,
          workflow: feature.workflow
        }
      end)

    {:ok, run_id} =
      Writer.open_run(repo_id, %{features: rows, settings: %{}, scope: :ad_hoc, layout: layout})

    {repo_id, run_id}
  end

  defp record(run_key, feature_id, phase, bugfix_attempt) do
    now = DateTime.utc_now()

    :ok =
      Writer.record_phase_attempt(run_key, %{
        attempt: %{
          feature_id: feature_id,
          phase: phase,
          ordinal: bugfix_attempt || 1,
          step: 1,
          label: Atom.to_string(phase),
          started_at: now,
          ended_at: now,
          duration_ms: 1,
          outcome: :ok,
          model: "opus",
          cost_usd: 0.1,
          cost_kind: :actual,
          bugfix_attempt: bugfix_attempt
        },
        cost: %{amount_usd: 0.1, kind: :actual},
        checkpoint: nil,
        transcript: nil
      })
  end

  defp finish(features, run_key) do
    {:ok, pid} =
      Coordinator.start_link(
        features: features,
        runner: fn feature, notify -> notify.(feature.id, :done, nil) end,
        owner: self(),
        run_key: run_key
      )

    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    assert_receive {:run_complete, report}, 1_000
    report
  end

  defp status_text(report),
    do:
      Report.format_status(%{
        per_feature: %{},
        totals: %{},
        spend: 0.0,
        finished?: true,
        report: report
      })

  test "only bug fixes are listed, with the highest attempt each reached" do
    features = [feat("003", 3, :bugfix), feat("004", 4, :sdd)]
    run_key = open_run(features)

    record(run_key, "003", :assess, 1)
    record(run_key, "003", :assess, 2)
    record(run_key, "004", :specify, nil)

    report = finish(features, run_key)

    assert report.bugfix == %{"003" => %{attempts: 2}}

    out = status_text(report)
    assert out =~ "bugfix: 003 attempts=2"
    refute out =~ "bugfix: 004"
  end

  test "a spec-driven run's report and status text carry nothing about bug fixes" do
    features = [feat("005", 5, :sdd)]
    run_key = open_run(features)
    record(run_key, "005", :specify, nil)

    report = finish(features, run_key)

    assert report.bugfix == nil
    refute status_text(report) =~ "bugfix"
    assert status_text(report) == status_text(Map.delete(report, :bugfix))
  end

  test "an ended attempt's outcome joins the report entry and the status line (072)" do
    features = [feat("003", 3, :bugfix)]
    run_key = open_run(features)

    now = DateTime.utc_now()

    :ok =
      Writer.record_phase_attempt(run_key, %{
        attempt: %{
          feature_id: "003",
          phase: :review,
          ordinal: 1,
          step: 2,
          label: "review",
          started_at: now,
          ended_at: now,
          duration_ms: 1,
          outcome: :ok,
          model: "opus",
          cost_usd: 0.1,
          cost_kind: :actual,
          bugfix_attempt: 1
        },
        bugfix_outcome: %{
          attempt: 1,
          refix: 0,
          route: :reassess,
          cause: {:rejected, "wrong module"},
          at: now
        }
      })

    report = finish(features, run_key)

    assert %{"003" => %{attempts: 1, outcomes: [%{attempt: 1, route: :reassess}]}} = report.bugfix

    assert status_text(report) =~
             "bugfix: 003 attempts=1 · attempt 1 ended: review rejected the assessment: wrong module"
  end
end
