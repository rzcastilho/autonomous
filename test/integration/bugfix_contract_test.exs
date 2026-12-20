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

  # 072 probe target: the fix is applied (`add` sums) and carries a test it added that is wrong on
  # purpose (2 + 3 is not 6). `test_calc.py` is therefore the fix's own test file.
  @refix_files %{
    "calc.py" => "def add(a, b):\n    return a + b\n",
    "test_calc.py" => """
    import unittest

    from calc import add


    class CalcTest(unittest.TestCase):
        def test_add_zero(self):
            self.assertEqual(add(2, 0), 2)

        def test_add_positive(self):
            self.assertEqual(add(2, 3), 6)


    if __name__ == "__main__":
        unittest.main()
    """,
    "README.md" =>
      "# calc\n\n`add(a, b)` returns the sum of `a` and `b`. Tests: `python3 -m unittest`.\n"
  }

  @refix_assessment """
  # Bug Assessment: add() subtracts instead of adding

  - **Slug**: 001-add-subtracts
  - **Created**: 2026-12-20
  - **Source**: pasted text
  - **Verdict**: valid
  - **Severity**: high

  ## Symptom

  `add(2, 3)` returned -1; the README documents the sum, 5.

  ## Reproduction

  Run `python3 -c "from calc import add; print(add(2, 3))"`; expected `5`.

  ## Suspected Code Paths

  - `calc.py:2` — `return a - b` where `+` is meant.

  ## Root Cause Hypothesis

  Confidence: high. The operator is wrong.

  ## Proposed Remediation

  Change `-` to `+` in `calc.py` and add a test for a non-zero second operand in `test_calc.py`.

  ## Open Questions

  None.
  """

  @refix_fix_report """
  # Bug Fix: add() subtracts instead of adding

  - **Slug**: 001-add-subtracts
  - **Fixed**: 2026-12-20
  - **Assessment**: ./assessment.md
  - **Status**: applied

  ## Summary

  Changed `a - b` to `a + b` in `calc.py` and added `test_add_positive` to `test_calc.py`.

  ## Changes

  | File | Change | Notes |
  |------|--------|-------|
  | `calc.py` | modified | operator `-` → `+` |
  | `test_calc.py` | modified | added `test_add_positive` |

  ## Tests Added or Updated

  - `test_calc.py::CalcTest::test_add_positive` — pins `add(2, 3)`.

  ## Local Verification

  Not run.

  ## Deviations from Assessment

  None.
  """

  test "assess, fix and test write reports that parse" do
    observed = run_phases(@report, [])

    File.mkdir_p!(Path.dirname(@evidence_path))
    File.write!(@evidence_path, Jason.encode!(observed, pretty: true))
  end

  # 072 T056 / quickstart section 9. The target already holds the fix (`add` sums) and a new test the
  # "fix" added that asserts a wrong value, with the assessment and fix reports a real `assess` and
  # `fix` would have written. Only `test` runs, with the re-fix bound on, so the failing check is
  # certain: the probe is whether a real `test` session writes the `Reassess` field and tags the
  # failing fix-added test with `[fix-test: <path>]` in the form `BugReport.parse_test/1` reads.
  test "test session writes the 072 markers in parseable form" do
    observed =
      run_phases(@report, [bugfix_max_refixes: 1],
        files: @refix_files,
        phases: [test: &BugReport.parse_test/1],
        seed_reports: [assess: @refix_assessment, fix: @refix_fix_report]
      )

    text = observed.test["report"]
    assert {:ok, parsed} = BugReport.parse_test(text)

    assert parsed.reassess in [:no, :yes], "no readable Reassess field:\n#{text}"

    failing = Enum.reject(parsed.checks, &(&1.result == :pass))
    assert failing != [], "the seeded wrong test did not fail:\n#{text}"

    assert Enum.any?(failing, &("test_calc.py" in &1.fix_tests)),
           "no failing check carries [fix-test: test_calc.py]:\n#{text}"

    # Marker discipline: a failure outside the fix's own tests must not carry one. Here every
    # failure comes from the seeded test, so the reproduction row (the report's own symptom)
    # must pass and carry none.
    repro = Enum.find(parsed.checks, &(&1.kind == :reproduction))
    assert repro && repro.result == :pass && repro.fix_tests == [], "reproduction row:\n#{text}"

    evidence = Path.rootname(@evidence_path) <> "-072.json"
    File.write!(evidence, Jason.encode!(observed, pretty: true))
  end

  defp run_phases(report_text, request_opts, probe \\ []) do
    dir = seed_target(Keyword.get(probe, :files, @files))

    phases =
      Keyword.get(probe, :phases,
        assess: &BugReport.parse_assessment/1,
        fix: &BugReport.parse_fix/1,
        test: &BugReport.parse_test/1
      )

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
    File.write!(report, report_text)

    # Reports an earlier phase would have written, for a probe that runs a later phase alone.
    for {phase, text} <- Keyword.get(probe, :seed_reports, []) do
      file = Path.join(dir, BugDir.file(feature, 1, BugDir.report_kind(phase)))
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, text)
    end

    for {phase, parse} <- phases, into: %{} do
      request =
        PhaseRequest.build(feature, phase, [cwd: dir, container_engine: false] ++ request_opts)

      result = PhaseSession.run(request, request.deadline_ms)
      assert result.status == :ok, "#{phase}: session failed: #{inspect(result.error)}"

      file = Path.join(dir, BugDir.file(feature, 1, BugDir.report_kind(phase)))
      assert File.exists?(file), "#{phase}: no report at #{file}"

      text = File.read!(file)
      assert {:ok, parsed} = parse.(text), "#{phase}: report did not parse:\n#{text}"

      {phase, %{"report" => text, "parsed" => inspect(parsed)}}
    end
  end

  defp seed_target(files) do
    dir = Path.join(System.tmp_dir!(), "bugfix_it_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)

    Enum.each(files, fn {name, body} -> File.write!(Path.join(dir, name), body) end)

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
