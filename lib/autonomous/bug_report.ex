defmodule Autonomous.BugReport do
  @moduledoc """
  Pure reader of the four bugfix report files (feature 070,
  contracts/bug-reports.md). The only module that knows their wording: the
  upstream Spec Kit `bug` extension (1.0.2) writes `assessment.md`, `fix.md`
  and `test.md`; our review session writes `review.md`.

  Each parser returns `{:ok, map}` or `:unfilled` — the outcome field is absent,
  still lists the template's alternatives, or holds a value outside the
  contract. No outcome is ever invented.
  """

  @verdicts %{
    "valid" => :valid,
    "likely valid, needs reproduction" => :needs_reproduction,
    "invalid" => :invalid
  }
  @severities %{"critical" => :critical, "high" => :high, "medium" => :medium, "low" => :low}
  @decisions %{"approve" => :approve, "reject" => :reject}
  @statuses %{"applied" => :applied, "partial" => :partial, "not-applied" => :not_applied}
  @results %{"verified" => :verified, "partial" => :partial, "failed" => :failed}
  @check_results %{
    "pass" => :pass,
    "fail" => :fail,
    "skipped" => :skipped,
    "not-run" => :not_run
  }

  # The rows FR-013a requires, by the start of their `Check` cell.
  @required_checks [
    "Reproduction (post-fix)": "reproduction",
    "New / updated tests": "new / updated tests",
    "Regression suite": "regression suite"
  ]

  @marker ~r/\[NEEDS CLARIFICATION(?::\s*([^\]]*))?\]/
  @reassess ~r/re-?(run|assess)|speckit[.-]bug[.-]assess/i

  @type assessment :: %{
          verdict: :valid | :needs_reproduction | :invalid,
          severity: :critical | :high | :medium | :low | nil,
          open_questions: [String.t()],
          invalid_reason: String.t() | nil
        }
  @type review :: %{decision: :approve | :reject, reasons: String.t()}
  @type fix :: %{
          status: :applied | :partial | :not_applied,
          reassess?: boolean(),
          deviations: String.t()
        }
  @type check :: %{check: String.t(), result: :pass | :fail | :skipped | :not_run | :unknown}
  @type verification :: %{
          result: :verified | :partial | :failed,
          checks: [check()],
          unconfirmed: [String.t()]
        }

  @spec parse_assessment(String.t()) :: {:ok, assessment()} | :unfilled
  def parse_assessment(text) do
    text = normalize(text)

    with {:ok, verdict} <- field(text, "Verdict", @verdicts) do
      severity =
        case field(text, "Severity", @severities) do
          {:ok, severity} -> severity
          :unfilled -> nil
        end

      {:ok,
       %{
         verdict: verdict,
         severity: severity,
         open_questions: open_questions(text),
         invalid_reason: invalid_reason(verdict, text)
       }}
    end
  end

  @spec parse_review(String.t()) :: {:ok, review()} | :unfilled
  def parse_review(text) do
    text = normalize(text)

    with {:ok, decision} <- field(text, "Decision", @decisions) do
      {:ok, %{decision: decision, reasons: section(text, "Reasons")}}
    end
  end

  @spec parse_fix(String.t()) :: {:ok, fix()} | :unfilled
  def parse_fix(text) do
    text = normalize(text)

    with {:ok, status} <- field(text, "Status", @statuses) do
      deviations = section(text, "Deviations from Assessment")

      {:ok,
       %{
         status: status,
         reassess?: deviations != "" and Regex.match?(@reassess, deviations),
         deviations: deviations
       }}
    end
  end

  @spec parse_test(String.t()) :: {:ok, verification()} | :unfilled
  def parse_test(text) do
    text = normalize(text)

    with {:ok, result} <- field(text, "Result", @results) do
      checks = text |> section("Checks Performed") |> checks()
      {:ok, %{result: result, checks: checks, unconfirmed: unconfirmed(checks)}}
    end
  end

  defp normalize(text) do
    text
    |> String.replace_prefix("\uFEFF", "")
    |> String.replace("\r\n", "\n")
  end

  # `- **Name**: value`, the upstream bullet form.
  defp field(text, name, values) do
    pattern = Regex.compile!("^[ \\t]*[-*][ \\t]+\\*\\*#{name}\\*\\*:[ \\t]*(.*)$", "mi")

    with [_, raw] <- Regex.run(pattern, text),
         {:ok, value} <- Map.fetch(values, clean(raw)) do
      {:ok, value}
    else
      _ -> :unfilled
    end
  end

  defp clean(raw) do
    raw
    |> String.replace(["*", "`"], "")
    |> String.trim()
    |> String.replace(~r/[\s.,;:!]+\z/, "")
    |> String.downcase()
  end

  # The body under `## <heading>`, up to the next `## ` heading.
  defp section(text, heading) do
    pattern = Regex.compile!("^\\#\\#[ \\t]+#{Regex.escape(heading)}[ \\t]*$", "mi")

    case Regex.split(pattern, text, parts: 2) do
      [_, rest] ->
        rest |> String.split(~r/^\#\#[ \t]/m, parts: 2) |> List.first() |> String.trim()

      _ ->
        ""
    end
  end

  # One question per marker, named once: the template repeats a question under
  # "Reproduction" and "Open Questions". `…` is the template's own placeholder;
  # a bare marker names the line it sits on.
  defp open_questions(text) do
    text
    |> String.split("\n")
    |> Enum.flat_map(&questions_on/1)
    |> Enum.uniq()
  end

  defp questions_on(line) do
    @marker
    |> Regex.scan(line)
    |> Enum.flat_map(fn
      [_bare] -> [String.trim(line)]
      [_, question] -> question |> String.trim() |> real_question()
    end)
  end

  defp real_question(question) when question in ["", "…", "..."], do: []
  defp real_question(question), do: [question]

  # Upstream has no field for why: the root-cause paragraph, else the symptom.
  defp invalid_reason(:invalid, text) do
    ["Root Cause Hypothesis", "Symptom"]
    |> Enum.map(&first_paragraph(section(text, &1)))
    |> Enum.find(&(&1 != nil))
  end

  defp invalid_reason(_verdict, _text), do: nil

  defp first_paragraph(""), do: nil

  defp first_paragraph(body) do
    body |> String.split(~r/\n\s*\n/, parts: 2) |> List.first() |> String.replace("\n", " ")
  end

  defp checks(body) do
    body
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.filter(&String.starts_with?(&1, "|"))
    |> Enum.map(&cells/1)
    |> Enum.flat_map(fn
      [check, _action, result | _] -> check_row(check, result)
      _ -> []
    end)
  end

  # A pipe inside a code span (`pytest | tail`) does not end a cell.
  defp cells(row) do
    row
    |> String.replace(~r/`[^`]*`|\\\|/, "code")
    |> String.split("|")
    |> Enum.drop(1)
    |> Enum.map(&String.trim/1)
  end

  defp check_row(check, result) do
    cond do
      check == "Check" -> []
      Regex.match?(~r/\A:?-+:?\z/, check) -> []
      true -> [%{check: check, result: Map.get(@check_results, clean(result), :unknown)}]
    end
  end

  defp unconfirmed(checks) do
    Enum.flat_map(@required_checks, fn {name, prefix} ->
      case Enum.filter(checks, &String.starts_with?(String.downcase(&1.check), prefix)) do
        [] -> [Atom.to_string(name)]
        rows -> for %{result: result, check: check} <- rows, result != :pass, do: check
      end
    end)
  end
end
