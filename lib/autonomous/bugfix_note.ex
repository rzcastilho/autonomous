defmodule Autonomous.BugfixNote do
  @moduledoc """
  What a bug fix adds to its pull request and to the run report (feature 070,
  contracts/operator-interface.md). Pure.
  """

  alias Autonomous.{BugDir, Feature}

  @type context :: %{
          feature: Feature.t(),
          attempt: pos_integer(),
          limit: pos_integer(),
          severity: atom() | nil
        }

  @reports [Assessment: :assessment, Review: :review, Fix: :fix, Test: :test]

  @doc """
  The `## Bug fix` section (starting with a newline pair), or `""` for a spec-driven feature.
  """
  @spec pr_note(context() | nil) :: String.t()
  def pr_note(%{feature: %Feature{workflow: :bugfix} = feature} = context) do
    reports =
      Enum.map_join(@reports, "\n", fn {name, kind} ->
        "- #{name}: `#{BugDir.file(feature, context.attempt, kind)}`"
      end)

    "\n\n## Bug fix\n\nSeverity: #{context.severity || "unknown"} · " <>
      "attempts used: #{context.attempt} of #{context.limit}\n\n" <> reports
  end

  def pr_note(_context), do: ""

  @doc "`014 attempts=2` for a bug fix's recorded attempts, `nil` when none is one."
  @spec report_line(String.t(), [map()]) :: String.t() | nil
  def report_line(feature_id, attempts) do
    case for(%{bugfix_attempt: n} <- attempts, is_integer(n), do: n) do
      [] -> nil
      numbers -> "#{feature_id} attempts=#{Enum.max(numbers)}"
    end
  end
end
