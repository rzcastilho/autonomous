defmodule Autonomous.BugDir do
  @moduledoc """
  Pure naming of a bugfix feature's report directories (feature 070,
  data-model.md "Bug report directory"). One directory per attempt under
  `.specify/bugs/`, every path relative to the worktree. No filesystem access:
  callers check existence themselves.
  """

  alias Autonomous.Feature

  @root ".specify/bugs/"
  @files [
    assessment: "assessment.md",
    review: "review.md",
    fix: "fix.md",
    test: "test.md",
    needs_human: "needs-human.md"
  ]
  # The report each phase writes, in phase order.
  @phase_reports [assess: :assessment, review: :review, fix: :fix, test: :test]

  @type kind :: :assessment | :review | :fix | :test | :needs_human
  @type phase :: :assess | :review | :fix | :test

  @doc "The slug every bug command is given: `<spec_id>-<slug>[-<attempt>]`."
  @spec slug(Feature.t(), pos_integer()) :: String.t()
  def slug(%Feature{} = feature, 1), do: "#{Feature.spec_id(feature)}-#{feature.slug}"

  def slug(%Feature{} = feature, attempt) when is_integer(attempt) and attempt > 1,
    do: "#{slug(feature, 1)}-#{attempt}"

  @doc "The attempt's report directory."
  @spec path(Feature.t(), pos_integer()) :: String.t()
  def path(feature, attempt), do: @root <> slug(feature, attempt)

  @doc "One of the attempt's report files."
  @spec file(Feature.t(), pos_integer(), kind()) :: String.t()
  def file(feature, attempt, kind),
    do: Path.join(path(feature, attempt), Keyword.fetch!(@files, kind))

  @doc "The report kind `phase` writes."
  @spec report_kind(phase()) :: kind()
  def report_kind(phase), do: Keyword.fetch!(@phase_reports, phase)

  @doc "The previous attempt's reports, given as evidence to attempt n's assess."
  @spec evidence(Feature.t(), pos_integer()) :: [String.t()]
  def evidence(_feature, 1), do: []

  def evidence(feature, attempt) when attempt > 1 do
    for {_phase, kind} <- @phase_reports, do: file(feature, attempt - 1, kind)
  end

  @doc """
  The highest attempt among `dir_names` — the report directories that hold an
  `assessment.md` — or `nil`. The recovery fallback when no checkpoint recorded
  the attempt.
  """
  @spec latest_attempt(Feature.t(), [String.t()]) :: pos_integer() | nil
  def latest_attempt(%Feature{} = feature, dir_names) do
    base = Regex.escape(slug(feature, 1))
    pattern = Regex.compile!("\\A" <> base <> "(?:-([1-9][0-9]*))?\\z")

    dir_names
    |> Enum.flat_map(fn name ->
      case Regex.run(pattern, name) do
        [_] -> [1]
        [_, attempt] -> [String.to_integer(attempt)]
        nil -> []
      end
    end)
    |> Enum.max(fn -> nil end)
  end

  @doc """
  The `fix` and `test` reports of the attempt and the names they are kept under for re-fix `k`
  (feature 072, research R5): `[{from, to}]`, `fix.md → fix.refix-<k>.md` and
  `test.md → test.refix-<k>.md`. A re-fix session clears the canonical names before it starts,
  so the report it has to address is archived first.
  """
  @spec archive_names(Feature.t(), pos_integer(), pos_integer()) :: [{String.t(), String.t()}]
  def archive_names(feature, attempt, k) when is_integer(k) and k >= 1 do
    for kind <- [:fix, :test] do
      from = file(feature, attempt, kind)
      {from, Path.rootname(from) <> ".refix-#{k}.md"}
    end
  end

  @doc "The directory holding every report; nothing under it is ever reverted."
  @spec keep_prefix() :: String.t()
  def keep_prefix, do: @root

  @doc """
  The reports of `phase` and of every later phase of the attempt, removed before
  each session so the upstream command never finds an existing report
  (FR-020a).
  """
  @spec clear_from(Feature.t(), pos_integer(), phase()) :: [String.t()]
  def clear_from(feature, attempt, phase) do
    @phase_reports
    |> Keyword.keys()
    |> Enum.drop_while(&(&1 != phase))
    |> Enum.map(&file(feature, attempt, report_kind(&1)))
  end
end
