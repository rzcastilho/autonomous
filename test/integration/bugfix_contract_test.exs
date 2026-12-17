defmodule Autonomous.BugfixContractTest do
  @moduledoc """
  070 T054: run the three real `speckit-bug-*` skills on a seeded target and check that
  every report they write parses. Opt-in, real CLI, costs money, needs `specify` with the
  `bug` extension and `claude-agent-acp` (run it in the container):

      mise exec -- mix test --include integration test/integration/bugfix_contract_test.exs

  The runtime image has no `specify`: prepare the scaffold on the host first, in the
  git-ignored `tmp/` the container mounts.

      mkdir -p tmp/bugfix-contract-scaffold && cd tmp/bugfix-contract-scaffold
      specify init --here --integration claude --force --non-interactive
      specify extension add bug

  The reports and their parsed fields go to `tmp/bugfix-contract-observation.json`;
  `docs/harness-contract.md` ("bug extension") is written from it.
  """
  use ExUnit.Case, async: false

  alias Autonomous.{BugDir, BugReport, Feature, PhaseRequest, PhaseSession}

  @moduletag :integration
  @moduletag timeout: 1_800_000

  @scaffold Path.expand("../../tmp/bugfix-contract-scaffold", __DIR__)
  @evidence_path Path.expand("../../tmp/bugfix-contract-observation.json", __DIR__)

  # One seeded bug: `add` subtracts.
  @files %{
    "calc.py" => "def add(a, b):\n    return a - b\n",
    "test_calc.py" => """
    import unittest

    from calc import add


    class CalcTest(unittest.TestCase):
        def test_add_zero(self):
            self.assertEqual(add(2, 0), 2)


    if __name__ == "__main__":
        unittest.main()
    """,
    "README.md" =>
      "# calc\n\n`add(a, b)` returns the sum of `a` and `b`. Tests: `python3 -m unittest`.\n"
  }

  @report "`add(2, 3)` returns -1 instead of 5. Seen in calc.py."

  test "assess, fix and test write reports that parse" do
    dir = seed_target()

    feature = %Feature{
      id: "001",
      number: 1,
      slug: "add-subtracts",
      path: "report.md",
      group: :ad_hoc,
      workflow: :bugfix
    }

    # Where the prompt tells the session to read the report from.
    report = Path.join(dir, PhaseRequest.report_ref(feature, nil))
    File.mkdir_p!(Path.dirname(report))
    File.write!(report, @report)

    observed =
      for {phase, parse} <- [
            assess: &BugReport.parse_assessment/1,
            fix: &BugReport.parse_fix/1,
            test: &BugReport.parse_test/1
          ],
          into: %{} do
        request = PhaseRequest.build(feature, phase, cwd: dir, container_engine: false)
        result = PhaseSession.run(request, request.deadline_ms)
        assert result.status == :ok, "#{phase}: session failed: #{inspect(result.error)}"

        file = Path.join(dir, BugDir.file(feature, 1, BugDir.report_kind(phase)))
        assert File.exists?(file), "#{phase}: no report at #{file}"

        text = File.read!(file)
        assert {:ok, parsed} = parse.(text), "#{phase}: report did not parse:\n#{text}"

        {phase, %{"report" => text, "parsed" => inspect(parsed)}}
      end

    File.mkdir_p!(Path.dirname(@evidence_path))
    File.write!(@evidence_path, Jason.encode!(observed, pretty: true))
  end

  defp seed_target do
    dir = Path.join(System.tmp_dir!(), "bugfix_it_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)

    Enum.each(@files, fn {name, body} -> File.write!(Path.join(dir, name), body) end)

    run!(dir, "git", ["init", "-q"])

    scaffold(dir)
    run!(dir, "git", ["add", "-A"])

    run!(dir, "git", [
      "-c",
      "user.name=it",
      "-c",
      "user.email=it@example.invalid",
      "-c",
      "commit.gpgsign=false",
      "commit",
      "-q",
      "-m",
      "seed"
    ])

    dir
  end

  defp scaffold(dir) do
    if File.dir?(@scaffold) do
      for name <- [".claude", ".specify"],
          do: File.cp_r!(Path.join(@scaffold, name), Path.join(dir, name))
    else
      run!(dir, "specify", [
        "init",
        "--here",
        "--integration",
        "claude",
        "--force",
        "--non-interactive"
      ])

      run!(dir, "specify", ["extension", "add", "bug"])
    end
  end

  defp run!(dir, command, args) do
    {out, status} = System.cmd(command, args, cd: dir, stderr_to_stdout: true)
    assert status == 0, "#{command} #{Enum.join(args, " ")} failed:\n#{out}"
  end
end
