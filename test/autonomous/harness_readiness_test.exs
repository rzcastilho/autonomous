defmodule Autonomous.HarnessReadinessTest do
  @moduledoc """
  Feature 066, US3 (T037, FR-008): a routed harness is usable only when its CLI is installed and
  one credential (a variable or a login file) is present. The check sends no prompt: status and
  files only. Credential values never reach a refusal.
  """
  use ExUnit.Case, async: true

  alias Autonomous.{HarnessReadiness, Report}

  @installed {:ok, %{installed: true, compatible: true, error: nil}}

  defp home do
    dir = Path.join(System.tmp_dir!(), "hr_home_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  defp opts(extra) do
    Keyword.merge(
      [env: %{}, home: home(), status: fn _name -> @installed end, enforce?: true],
      extra
    )
  end

  test "installed with a credential variable passes" do
    assert :ok = HarnessReadiness.check("claude", opts(env: %{"ANTHROPIC_API_KEY" => "sk-x"}))
  end

  test "installed with a login file passes" do
    h = home()
    File.mkdir_p!(Path.join(h, ".claude"))
    File.write!(Path.join(h, ".claude/.credentials.json"), "{}")
    assert :ok = HarnessReadiness.check("claude", opts(home: h))
  end

  test "a blank variable does not count" do
    assert {:error, {:harness_credentials_missing, "claude", names}} =
             HarnessReadiness.check("claude", opts(env: %{"ANTHROPIC_API_KEY" => "  "}))

    assert "ANTHROPIC_API_KEY" in names
    assert ".claude/.credentials.json" in names
  end

  test "each harness is judged by its own description" do
    # The Claude key does not make the stub ready, and the stub's login file does not help Claude.
    env = %{"ANTHROPIC_API_KEY" => "sk-x"}

    assert {:error, {:harness_credentials_missing, "stub", ["STUB_API_KEY", ".stub/auth.json"]}} =
             HarnessReadiness.check("stub", opts(env: env))

    assert :ok = HarnessReadiness.check("stub", opts(env: %{"STUB_API_KEY" => "k"}))
  end

  test "a CLI that is not installed or not compatible is refused" do
    missing = fn _ -> {:ok, %{installed: false, compatible: false, error: :enoent}} end

    assert {:error, {:harness_not_installed, "claude", :enoent}} =
             HarnessReadiness.check(
               "claude",
               opts(status: missing, env: %{"ANTHROPIC_API_KEY" => "k"})
             )

    old = fn _ -> {:ok, %{installed: true, compatible: false, error: nil}} end

    assert {:error, {:harness_not_installed, "claude", :incompatible}} =
             HarnessReadiness.check(
               "claude",
               opts(status: old, env: %{"ANTHROPIC_API_KEY" => "k"})
             )

    failing = fn _ -> {:error, :boom} end

    assert {:error, {:harness_not_installed, "claude", :boom}} =
             HarnessReadiness.check("claude", opts(status: failing))
  end

  test "outside the container both problems warn instead of refusing" do
    assert :ok = HarnessReadiness.check("claude", opts(enforce?: false))
    gone = fn _ -> {:error, :nope} end
    assert :ok = HarnessReadiness.check("claude", opts(enforce?: false, status: gone))
  end

  test "no prompt is sent: only the status function is consulted" do
    parent = self()

    status = fn name ->
      send(parent, {:status, name})
      @installed
    end

    assert {:error, _} = HarnessReadiness.check("claude", opts(status: status))
    assert_received {:status, "claude"}
    refute_received _
  end

  test "check_all collects one problem per harness" do
    assert {:error,
            [
              {:harness_credentials_missing, "claude", _},
              {:harness_credentials_missing, "stub", _}
            ]} =
             HarnessReadiness.check_all(["claude", "stub"], opts([]))

    assert :ok =
             HarnessReadiness.check_all(
               ["claude", "stub"],
               opts(env: %{"ANTHROPIC_API_KEY" => "k", "STUB_API_KEY" => "k"})
             )
  end

  describe "rendered refusals" do
    test "credentials: names the harness, the variables and the login file; never a value" do
      text =
        Report.format_reason(
          {:harness_credentials_missing, "claude",
           ["CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_API_KEY", ".claude/.credentials.json"]}
        )

      assert text ==
               "harness Claude Code: no usable credentials (set one of CLAUDE_CODE_OAUTH_TOKEN, " <>
                 "ANTHROPIC_API_KEY, or log in: .claude/.credentials.json)"
    end

    test "integration directory: names the harness, the directory and the install hint" do
      assert Report.format_reason(
               {:harness_integration_missing, "stub", ".stub/skills", "stub-init --here"}
             ) ==
               "harness Stub Harness: .stub/skills missing in the target; install it with: stub-init --here"
    end

    test "a preflight list joins them" do
      text =
        Report.format_reason(
          {:preflight,
           [
             {:harness_integration_missing, "claude", ".claude/skills", "x"},
             {:harness_credentials_missing, "stub", ["STUB_API_KEY"]}
           ]}
        )

      assert text =~ "harness Claude Code: .claude/skills missing"
      assert text =~ "; harness Stub Harness: no usable credentials (set one of STUB_API_KEY)"
    end

    test "init: the readiness refusal closes with its own line" do
      text =
        Report.format_reason(
          {:init_harness_unready, {:harness_credentials_missing, "claude", ["ANTHROPIC_API_KEY"]}}
        )

      assert text =~ "harness Claude Code: no usable credentials"
      assert text =~ "nothing was started"
    end
  end
end
