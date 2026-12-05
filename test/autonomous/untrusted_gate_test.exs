defmodule Autonomous.UntrustedGateTest do
  # 039: the untrusted-workspace gate was strict-only; with one containment
  # behaviour every site only warns — the observation is recorded on the
  # result, never signalled, never fails the phase.
  # async: false — the fake ACP agent is installed through the global :jido_harness provider config.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Autonomous.Actions.{RunAutoRemediation, RunFeaturePhase, RunRemediation}
  alias Autonomous.{FakeAcp, Feature, Pipeline}

  @untrusted ~s(Ignoring 6 permissions.allow entries from .claude/settings.json: this workspace has not been trusted. Set projects["/x/repo"].hasTrustDialogAccepted: true in /home/u/.claude.json.)

  # The fake agent writes an untrusted-workspace line to its stderr (exactly what the CLI
  # does), then succeeds; the harness turns it into a `:stderr` event for the trust collector.
  setup do
    on_exit(&FakeAcp.reset/0)
    :ok
  end

  defp use_sdk(:untrusted, line),
    do: FakeAcp.configure(%{sessions: [%{stderr: ["noise", line], steps: [%{text: "ok"}]}]})

  defp use_sdk(:quiet), do: FakeAcp.configure(%{sessions: [%{steps: [%{text: "ok"}]}]})

  defp ctx do
    %{
      agent: %{
        state: %{
          feature: %Feature{id: "001", number: 1, slug: "s", path: "p.md"},
          worktree: nil,
          layout: nil,
          phase: :analyze,
          session_id: nil,
          ledger: nil,
          cost_total: 0.0,
          history: [],
          resume_phase: nil,
          resume_prompt: nil,
          remediation_prompt: "fix",
          remediation_model: nil
        }
      }
    }
  end

  @sites [
    {:feature_phase, &RunFeaturePhase.run/2, %{phase: :converge}},
    {:auto_remediation, &RunAutoRemediation.run/2, %{prompt: "p", model: "sonnet", attempt: 1}},
    {:remediation, &RunRemediation.run/2, %{}}
  ]

  for {site, idx} <- Enum.with_index([:feature_phase, :auto_remediation, :remediation]) do
    describe "#{site}" do
      test "an observation only warns: outcome ok, no signal, recorded on the result" do
        {_, run, params} = Enum.at(@sites, unquote(idx))
        use_sdk(:untrusted, @untrusted)
        parent = self()

        log = capture_log(fn -> send(parent, {:r, run.(params, ctx())}) end)

        assert_received {:r, {:ok, u}}
        assert u.last_outcome == :ok
        refute Map.has_key?(u.last_signals, :untrusted_workspace)

        assert u.last_result.untrusted_workspace == %{
                 workspace: "/x/repo",
                 kinds: ["permissions.allow"]
               }

        assert log =~
                 "untrusted workspace /x/repo: CLI ignored permissions.allow from the committed pack; continuing"
      end

      test "no observation: no signal, nothing recorded" do
        {_, run, params} = Enum.at(@sites, unquote(idx))
        use_sdk(:quiet)

        {:ok, u} = quiet(fn -> run.(params, ctx()) end)
        assert u.last_outcome == :ok
        refute Map.has_key?(u.last_signals, :untrusted_workspace)
        assert u.last_result.untrusted_workspace == nil
      end
    end
  end

  defp quiet(fun) do
    parent = self()
    capture_log(fn -> send(parent, {:res, fun.()}) end)
    assert_received {:res, res}
    res
  end

  describe "Pipeline row" do
    @obs %{workspace: "/x/repo", kinds: ["permissions.allow"]}

    test "no pipeline gate: an untrusted observation is not a failure reason (039)" do
      assert Pipeline.next(:plan, :error, %{untrusted_workspace: @obs}) ==
               Pipeline.next(:plan, :error, %{})
    end
  end
end
