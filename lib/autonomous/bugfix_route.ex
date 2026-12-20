defmodule Autonomous.BugfixRoute do
  @moduledoc """
  Pure reading of a parsed `test` report for the routes feature 072 adds to the bugfix table
  (`contracts/bugfix-transitions.md`, rows 10a and 10b). `Bugfix.next/3` decides with these;
  nothing here touches git or a file (`BugfixRoute.Scan` and `DeferralGuard.Scan` are the edges).

  A *deferred* list is the `deferred` signal: one map per `[deferred: …]` marker with
  `check`, `accepted?` and the guard's `refusal`. `[]` when verify-after-merge is off, so the
  re-fix route alone never sees a deferral.
  """

  alias Autonomous.{Attachment, BugDir, Feature, PhaseRequest}

  @type deferred :: %{
          required(:check) => String.t(),
          required(:accepted?) => boolean(),
          optional(atom()) => term()
        }

  @doc """
  Whether every non-passing check of the report is a test the fix itself added or changed
  (FR-008, contract conditions 1-4), after setting aside the rows an accepted deferral covers.
  """
  @spec test_only?(map(), [deferred()]) :: boolean()
  def test_only?(%{result: result, unconfirmed: unconfirmed, checks: checks} = bug, deferred) do
    (result != :verified or unconfirmed != []) and
      required_pass?(checks) and
      bug_reassess_no?(bug) and
      match?([_ | _], failing(checks, deferred)) and
      Enum.all?(failing(checks, deferred), &(&1.fix_tests != []))
  end

  def test_only?(_bug, _deferred), do: false

  @doc """
  Whether reproduction and regression passed and every other non-passing check carries an
  accepted deferral, with at least one such deferral (FR-016, `deferrable?`). A deferral on
  reproduction or regression never counts: those rows must have passed.
  """
  @spec deferrable?(map(), [deferred()]) :: boolean()
  def deferrable?(%{checks: checks}, deferred) do
    required_pass?(checks) and
      Enum.all?(checks, &(&1.result == :pass or accepted?(&1, deferred))) and
      Enum.any?(checks, &(&1.result != :pass and accepted?(&1, deferred)))
  end

  def deferrable?(_bug, _deferred), do: false

  @doc "The checks a re-fix has to address: names of the non-passing rows no accepted deferral covers."
  @spec failing_checks(map(), [deferred()]) :: [String.t()]
  def failing_checks(%{checks: checks}, deferred \\ []),
    do: for(row <- failing(checks, deferred), do: row.check)

  @doc """
  The test files the report names as the fix's own (`[fix-test: …]`) on its non-passing rows,
  confirmed against `changes`, the attempt's own change set (FR-008a). `{:ok, paths}` when each is
  in it, `{:not_owned, paths}` with the ones that are not — and with every named path when the
  change set could not be read (`{:error, _}`), so an unreadable tree is never proof of
  ownership (Principle II).
  """
  @spec owned(map(), {:ok, [String.t()]} | {:error, term()}) ::
          {:ok, [String.t()]} | {:not_owned, [String.t()]}
  def owned(%{checks: checks}, changes) do
    named =
      checks
      |> Enum.reject(&(&1.result == :pass))
      |> Enum.flat_map(& &1.fix_tests)
      |> Enum.map(&normalize/1)
      |> Enum.uniq()

    case changes do
      {:ok, paths} ->
        set = MapSet.new(paths)

        case Enum.reject(named, &MapSet.member?(set, &1)) do
          [] -> {:ok, named}
          missing -> {:not_owned, missing}
        end

      _unreadable ->
        {:not_owned, named}
    end
  end

  @doc """
  The paths the orchestrator itself put on the branch and a revert never touches: the report
  directory, the bug report every attempt reads and its attachments. Shared by the revert and
  the ownership scan, so both agree on what is "this attempt's source change".
  """
  @spec keep_prefixes(Feature.t(), Autonomous.Layout.t() | nil) :: [String.t()]
  def keep_prefixes(%Feature{} = feature, layout) do
    [
      BugDir.keep_prefix(),
      PhaseRequest.report_ref(feature, layout),
      Attachment.directory(feature) <> "/"
    ]
  end

  # ---- internals ------------------------------------------------------------

  defp failing(checks, deferred),
    do: Enum.reject(checks, &(&1.result == :pass or accepted?(&1, deferred)))

  defp accepted?(%{check: check, kind: kind}, deferred) when kind in [:new_tests, :other],
    do: Enum.any?(deferred, &(&1.check == check and &1.accepted?))

  # A deferral on reproduction or regression is never accepted (it counts as not run).
  defp accepted?(_row, _deferred), do: false

  defp required_pass?(checks) do
    rows = fn kind -> Enum.filter(checks, &(&1.kind == kind)) end

    Enum.all?([:reproduction, :regression], fn kind ->
      case rows.(kind) do
        [] -> false
        found -> Enum.all?(found, &(&1.result == :pass))
      end
    end)
  end

  defp bug_reassess_no?(%{reassess: :no}), do: true
  defp bug_reassess_no?(_bug), do: false

  defp normalize(path), do: path |> String.trim() |> String.replace_prefix("./", "")
end
