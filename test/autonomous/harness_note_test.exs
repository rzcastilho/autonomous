defmodule Autonomous.HarnessNoteTest do
  use ExUnit.Case, async: true

  alias Autonomous.HarnessNote

  defp a(phase, harness \\ nil), do: %{phase: phase, harness: harness}

  describe "Claude-only attempts" do
    test "no note, no line — nil, an explicit default and a missing key all read as the default" do
      attempts = [a(:specify), a(:plan, "claude"), %{phase: :tasks}]

      refute HarnessNote.any_non_default?(attempts)
      assert HarnessNote.pr_note(attempts) == ""
      assert HarnessNote.report_line("001", attempts) == nil
    end

    test "an empty feature has no note" do
      assert HarnessNote.pr_note([]) == ""
      assert HarnessNote.report_line("001", []) == nil
    end
  end

  describe "a non-default harness ran" do
    setup do
      {:ok,
       attempts: [
         a(:specify),
         a(:plan, "claude"),
         a(:implement_chunk, "stub"),
         a(:implement_chunk, "stub"),
         a(:implement, "stub"),
         a(:auto_remediation, "stub")
       ]}
    end

    test "per_phase folds chunks into implement, keeps first-appearance order", %{
      attempts: attempts
    } do
      assert HarnessNote.per_phase(attempts) ==
               [
                 specify: ["claude"],
                 plan: ["claude"],
                 implement: ["stub"],
                 auto_remediation: ["stub"]
               ]
    end

    test "a phase retried on another route lists both harnesses, sorted" do
      attempts = [a(:implement_chunk, "stub"), a(:implement_chunk, "claude")]
      assert HarnessNote.per_phase(attempts) == [implement: ["claude", "stub"]]
    end

    test "report line names every phase", %{attempts: attempts} do
      assert HarnessNote.report_line("003", attempts) ==
               "003 specify=claude plan=claude implement=stub auto_remediation=stub"
    end

    test "pr note lists a labelled line per phase", %{attempts: attempts} do
      note = HarnessNote.pr_note(attempts)
      assert note =~ "\n\n## Harnesses\n\n"
      assert note =~ "- specify: Claude Code"
      assert note =~ "- implement: Stub Harness"
      refute String.ends_with?(note, "\n")
    end

    test "a harness this build does not ship keeps its recorded name" do
      assert HarnessNote.pr_note([a(:plan, "gone")]) =~ "- plan: gone"
    end
  end
end
