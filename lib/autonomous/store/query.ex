defmodule Autonomous.Store.Query do
  @moduledoc """
  Internal read API (018, contracts/store-api.md § 4). Transactional for
  anything feeding a resume, a gate, a cost decision, an export, or a prune
  (contracts/schema.md § Read discipline) — `capacity/0`'s measurement is the
  one exception, pure metadata that needs no transaction.
  """

  alias Autonomous.Config
  alias Autonomous.Store.{Ids, Mnesia, Records}

  @doc """
  `repo_id`'s runs, most recent first (FR-021), successful and unsuccessful
  alike. A damaged row is reported as `%{run_id:, damaged: true, reason:}`
  rather than dropped or defaulted (FR-008). Options: `:outcome` (atom or
  list), `:feature` (feature id), `:limit`, `:before` (run_id).
  """
  @spec runs(binary(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def runs(repo_id, filters \\ []) do
    case Mnesia.transaction(fn ->
           :speckit_run
           |> Mnesia.index_read(repo_id, :repo_id)
           |> Enum.map(&decode_run_summary/1)
         end) do
      {:ok, summaries} ->
        {:ok,
         summaries
         |> Enum.sort_by(& &1.run_id, :desc)
         |> apply_filters(filters)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Every feature of `repo_id`'s runs that was started from issue `number`
  (feature 051, FR-005a), read in one transaction. Each entry feeds
  `Autonomous.IssueGuard.blocking/2`.
  """
  @spec issue_features(binary(), pos_integer()) :: {:ok, [map()]} | {:error, term()}
  def issue_features(repo_id, number) do
    Mnesia.transaction(fn ->
      :speckit_run
      |> Mnesia.index_read(repo_id, :repo_id)
      |> Enum.flat_map(fn tuple ->
        case Records.decode(:speckit_run, tuple) do
          {:ok, %Records.Run{} = run} -> issue_entries(run, number)
          _ -> []
        end
      end)
    end)
  end

  defp issue_entries(%Records.Run{key: run_key, run_id: run_id, state: state}, number) do
    :speckit_feature_run
    |> Mnesia.index_read(run_key, :run_key)
    |> Enum.flat_map(fn tuple ->
      case Records.decode(:speckit_feature_run, tuple) do
        {:ok, %Records.FeatureRun{issue: %{number: ^number}} = f} ->
          [
            %{
              run_id: run_id,
              run_state: state,
              feature_id: f.feature_id,
              status: f.status,
              pr_url: f.pr_url,
              worktree_path: f.worktree_path
            }
          ]

        _ ->
          []
      end
    end)
  end

  @doc "Everything about one run except transcript bodies (FR-022)."
  @spec run({binary(), binary()}) ::
          {:ok, map()} | {:error, :absent} | {:error, {:damaged, term(), term()}}
  def run(run_key) do
    Mnesia.transaction(fn ->
      case Mnesia.read(:speckit_run, run_key) do
        [] ->
          {:error, :absent}

        [tuple] ->
          case Records.decode(:speckit_run, tuple) do
            {:ok, run} -> {:ok, build_run_detail(run)}
            {:error, _} = damaged -> damaged
          end
      end
    end)
    |> unwrap()
  end

  @doc "One feature's durable resume pointer."
  @spec checkpoint({binary(), binary()}, binary()) ::
          {:ok, map()} | {:error, :absent} | {:error, {:damaged, term(), term()}}
  def checkpoint({repo_id, run_id}, feature_id) do
    key = Ids.feature_key(repo_id, run_id, feature_id)

    Mnesia.transaction(fn ->
      case Mnesia.read(:speckit_checkpoint, key) do
        [] -> {:error, :absent}
        [tuple] -> Records.decode(:speckit_checkpoint, tuple)
      end
    end)
    |> unwrap()
  end

  @doc "One feature's allocated spec number, `nil` if unallocated (contracts/store-schema-v5.md §5)."
  @spec spec_number({binary(), binary()}, binary()) ::
          {:ok, pos_integer() | nil} | {:error, :absent} | {:error, {:damaged, term(), term()}}
  def spec_number({repo_id, run_id}, feature_id) do
    key = Ids.feature_key(repo_id, run_id, feature_id)

    Mnesia.transaction(fn ->
      case Mnesia.read(:speckit_feature_run, key) do
        [] ->
          {:error, :absent}

        [tuple] ->
          case Records.decode(:speckit_feature_run, tuple) do
            {:ok, feature} -> {:ok, feature.spec_number}
            {:error, _} = damaged -> damaged
          end
      end
    end)
    |> unwrap()
  end

  @doc "One interactive-clarify round, by its key (029)."
  @spec clarify_round(Ids.ordinal_id()) ::
          {:ok, map()} | {:error, :absent} | {:error, {:damaged, term(), term()}}
  def clarify_round(round_key) do
    Mnesia.transaction(fn ->
      case Mnesia.read(:speckit_clarify_round, round_key) do
        [] -> {:error, :absent}
        [tuple] -> Records.decode(:speckit_clarify_round, tuple)
      end
    end)
    |> unwrap()
  end

  @doc """
  Every `:open` interactive-clarify round for `run_key` (029) — feeds
  `Autonomous.pending_questions/0,1`. `[]` on a transaction failure
  rather than an error tuple, matching `in_flight/1`'s read-only tolerance.
  """
  @spec open_clarify_rounds({binary(), binary()}) :: [map()]
  def open_clarify_rounds(run_key) do
    case Mnesia.transaction(fn ->
           :speckit_clarify_round
           |> Mnesia.index_read(run_key, :run_key)
           |> index_decode(:speckit_clarify_round)
           |> Enum.filter(&(&1.outcome == :open))
         end) do
      {:ok, rounds} -> rounds
      {:error, _reason} -> []
    end
  end

  @doc "Every interactive-clarify round for `run_key`, any outcome (029, run-detail round history)."
  @spec clarify_rounds({binary(), binary()}) :: [map()]
  def clarify_rounds(run_key) do
    case Mnesia.transaction(fn ->
           :speckit_clarify_round
           |> Mnesia.index_read(run_key, :run_key)
           |> index_decode(:speckit_clarify_round)
         end) do
      {:ok, rounds} -> rounds
      {:error, _reason} -> []
    end
  end

  @doc """
  The harness of every phase attempt of `run_key`, as `%{feature_id, phase, harness}` rows
  (feature 066: the run report's harness line). `harness` is `nil` for a row written before 066.
  """
  @spec attempt_harnesses({binary(), binary()}) :: [map()]
  def attempt_harnesses(run_key) do
    case Mnesia.transaction(fn ->
           :speckit_phase_attempt
           |> Mnesia.index_read(run_key, :run_key)
           |> index_decode(:speckit_phase_attempt)
         end) do
      {:ok, attempts} ->
        for %{feature_key: {_repo, _run, feature_id}} = a <- attempts,
            do: %{feature_id: feature_id, phase: a.phase, harness: a.harness}

      {:error, _reason} ->
        []
    end
  end

  @doc "`%{feature_id => highest bugfix attempt}` of a run's recorded attempts (070)."
  @spec bugfix_attempts(tuple()) :: %{optional(String.t()) => pos_integer()}
  def bugfix_attempts(run_key) do
    case Mnesia.transaction(fn ->
           :speckit_phase_attempt
           |> Mnesia.index_read(run_key, :run_key)
           |> index_decode(:speckit_phase_attempt)
         end) do
      {:ok, attempts} ->
        for %{feature_key: {_repo, _run, id}, bugfix_attempt: n} <- attempts,
            is_integer(n),
            reduce: %{} do
          acc -> Map.update(acc, id, n, &max(&1, n))
        end

      {:error, _reason} ->
        %{}
    end
  end

  @doc """
  `%{feature_id => [outcome]}` of a run's bug fixes that recorded attempt outcomes (072), in the
  order they were written.
  """
  @spec bugfix_outcomes(tuple()) :: %{optional(String.t()) => [map()]}
  def bugfix_outcomes(run_key) do
    case Mnesia.transaction(fn ->
           :speckit_feature_run
           |> Mnesia.index_read(run_key, :run_key)
           |> index_decode(:speckit_feature_run)
         end) do
      {:ok, features} ->
        for %{feature_id: id, bugfix_outcomes: [_ | _] = outcomes} <- features, into: %{} do
          {id, outcomes}
        end

      {:error, _reason} ->
        %{}
    end
  end

  @doc """
  `%{feature_id => annotation}` of a run's bug fixes that were accepted as verify-after-merge
  (072, FR-019); a feature with none is absent.
  """
  @spec bugfix_verify_after_merge(tuple()) :: %{optional(String.t()) => map()}
  def bugfix_verify_after_merge(run_key) do
    case Mnesia.transaction(fn ->
           :speckit_feature_run
           |> Mnesia.index_read(run_key, :run_key)
           |> index_decode(:speckit_feature_run)
         end) do
      {:ok, features} ->
        for %{feature_id: id, verify_after_merge: %{} = annotation} <- features, into: %{} do
          {id, annotation}
        end

      {:error, _reason} ->
        %{}
    end
  end

  @doc "On-demand retrieval of one phase attempt's transcript, verbatim (FR-029)."
  @spec transcript(tuple()) ::
          {:ok, map()} | {:error, :absent} | {:error, {:damaged, term(), term()}}
  def transcript(attempt_id) do
    Mnesia.transaction(fn ->
      case Mnesia.read(:speckit_transcript, attempt_id) do
        [] -> {:error, :absent}
        [tuple] -> Records.decode(:speckit_transcript, tuple)
      end
    end)
    |> unwrap()
  end

  @doc "The `:in_flight` run for `repo_id`, if any (FR-034)."
  @spec in_flight_run(binary()) :: {:ok, map()} | :none | {:error, term()}
  def in_flight_run(repo_id) do
    Mnesia.transaction(fn ->
      :speckit_run
      |> Mnesia.index_read(repo_id, :repo_id)
      |> Enum.find_value(fn tuple ->
        case Records.decode(:speckit_run, tuple) do
          {:ok, %Records.Run{state: :in_flight} = run} -> run_summary(run)
          _ -> nil
        end
      end)
    end)
    |> case do
      {:ok, nil} -> :none
      {:ok, summary} -> {:ok, summary}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  The `:parked` run for `repo_id`, if any — mirrors `in_flight_run/1`. A
  parked run blocks new work for its repository until the operator resolves
  it (FR-020a, FR-020b, SC-009).
  """
  @spec parked_run(binary()) :: {:ok, map()} | :none | {:error, term()}
  def parked_run(repo_id) do
    Mnesia.transaction(fn ->
      :speckit_run
      |> Mnesia.index_read(repo_id, :repo_id)
      |> Enum.find_value(fn tuple ->
        case Records.decode(:speckit_run, tuple) do
          {:ok, %Records.Run{state: :parked} = run} -> run_summary(run)
          _ -> nil
        end
      end)
    end)
    |> case do
      {:ok, nil} -> :none
      {:ok, summary} -> {:ok, summary}
      {:error, reason} -> {:error, reason}
    end
  end

  # A run's removal deletes control rows across nine tables besides the
  # transcript rows already summed by `bytes`; this is a fixed per-row
  # estimate for those (contracts/capacity-and-prune.md § Prune rule 5) —
  # computed from stored counts, never by deleting and measuring.
  @row_bytes_estimate 200

  @doc """
  Bytes a run's removal would reclaim (contracts/capacity-and-prune.md §
  Prune rule 5): its transcripts' recorded `bytes` plus a fixed per-row
  estimate for every other row `prune_run/1` would delete.
  """
  @spec run_bytes(binary() | {binary(), binary()}) :: non_neg_integer()
  def run_bytes(run_key) do
    case Mnesia.transaction(fn -> run_bytes_in_transaction(run_key) end) do
      {:ok, bytes} -> bytes
      {:error, _} -> 0
    end
  end

  defp run_bytes_in_transaction(run_key) do
    phase_attempts = Mnesia.index_read(:speckit_phase_attempt, run_key, :run_key)

    transcript_bytes =
      phase_attempts
      |> Enum.map(&elem(&1, 1))
      |> Enum.reduce(0, fn attempt_id, acc ->
        case Mnesia.read(:speckit_transcript, attempt_id) do
          [tuple] -> acc + elem(tuple, 3)
          [] -> acc
        end
      end)

    control_row_count =
      1 +
        length(Mnesia.read(:speckit_run_settings, run_key)) +
        length(Mnesia.index_read(:speckit_settings_amendment, run_key, :run_key)) +
        length(Mnesia.index_read(:speckit_feature_run, run_key, :run_key)) +
        length(phase_attempts) +
        length(Mnesia.index_read(:speckit_checkpoint, run_key, :run_key)) +
        length(Mnesia.index_read(:speckit_escalation, run_key, :run_key)) +
        length(Mnesia.index_read(:speckit_remediation_attempt, run_key, :run_key)) +
        length(Mnesia.index_read(:speckit_cost_entry, run_key, :run_key))

    transcript_bytes + control_row_count * @row_bytes_estimate
  end

  @doc """
  Store capacity measurement: transcript bytes (`disc_only_copies`'
  `:memory`, already bytes) and whole-store bytes (a `File.stat/1` sum over
  the store dir) — neither reads table contents.
  """
  @spec capacity() :: %{used_bytes: non_neg_integer(), transcript_bytes: non_neg_integer()}
  def capacity do
    %{
      used_bytes: store_dir_bytes(),
      transcript_bytes: Mnesia.table_info(:speckit_transcript, :memory)
    }
  end

  # ---- internal -------------------------------------------------------------

  defp unwrap({:ok, inner}), do: inner
  defp unwrap({:error, reason}), do: {:error, reason}

  defp decode_run_summary(tuple) do
    case Records.decode(:speckit_run, tuple) do
      {:ok, run} ->
        run_summary(run)

      {:error, {:damaged, key, reason}} ->
        %{run_id: damaged_run_id(key), damaged: true, reason: reason}
    end
  end

  defp damaged_run_id({_repo_id, run_id}), do: run_id
  defp damaged_run_id(other), do: other

  defp run_summary(run) do
    %{
      key: run.key,
      run_id: run.run_id,
      state: run.state,
      outcome: run.outcome,
      started_at: run.started_at,
      ended_at: run.ended_at,
      duration_ms: run.duration_ms,
      spend_usd: effective_spend(run),
      record_complete?: run.record_complete?,
      halt_reason: run.halt_reason,
      stopped_by: run.stopped_by,
      stopped_reason: run.stopped_reason,
      superseded_by: run.superseded_by,
      continue_restore_failure: run.continue_restore_failure,
      scope: run.scope,
      layout: run.layout,
      feature_statuses: feature_statuses_for(run.key)
    }
  end

  # `spend_usd` is only written at `close_run/3` — a still-open run (in
  # flight or parked) carries its `0.0` default (writer.ex) here regardless
  # of what it actually spent. Fall back to the cost-entry roll-up (same
  # source `recovery.ex`'s `spend_of/1` uses to seed the `Ledger` on resume)
  # so an open run's history/detail view shows real spend instead of $0.00.
  defp effective_spend(%{spend_usd: spend}) when is_float(spend) and spend != 0.0, do: spend
  defp effective_spend(run), do: cost_entries_total(run.key)

  defp cost_entries_total(run_key) do
    :speckit_cost_entry
    |> index_read_decoded(run_key, :run_key)
    |> Enum.reduce(0.0, &(&1.amount_usd + &2))
  end

  defp feature_statuses_for(run_key) do
    :speckit_feature_run
    |> Mnesia.index_read(run_key, :run_key)
    |> Enum.reduce(%{}, fn tuple, acc ->
      case Records.decode(:speckit_feature_run, tuple) do
        {:ok, f} -> Map.put(acc, f.feature_id, f.status)
        {:error, _} -> acc
      end
    end)
  end

  defp build_run_detail(run) do
    settings = read_one(:speckit_run_settings, run.key)
    amendments = index_read_decoded(:speckit_settings_amendment, run.key, :run_key)

    features =
      :speckit_feature_run
      |> Mnesia.index_read(run.key, :run_key)
      |> index_decode(:speckit_feature_run)
      |> Enum.map(&feature_detail/1)

    %{
      run: run_summary(run),
      settings: (settings && settings.settings) || %{},
      sources: settings && settings.sources,
      amendments: amendments,
      cost_entries:
        :speckit_cost_entry
        |> Mnesia.index_read(run.key, :run_key)
        |> index_decode(:speckit_cost_entry)
        |> Enum.sort_by(& &1.id),
      features: features
    }
  end

  defp feature_detail(f) do
    %{
      feature_id: f.feature_id,
      slug: f.slug,
      path: f.path,
      number: f.number,
      group: f.group,
      created_at: f.created_at,
      status: f.status,
      terminal_reason: f.terminal_reason,
      branch: f.branch,
      worktree_path: f.worktree_path,
      pr_description: f.pr_description,
      pr_url: f.pr_url,
      started_at: f.started_at,
      ended_at: f.ended_at,
      advanced_with_findings: f.advanced_with_findings,
      spec_number: f.spec_number,
      attachments: f.attachments || [],
      issue: f.issue,
      workflow: f.workflow || :sdd,
      bugfix_outcomes: f.bugfix_outcomes || [],
      verify_after_merge: f.verify_after_merge,
      phase_attempts:
        :speckit_phase_attempt
        |> Mnesia.index_read(f.key, :feature_key)
        |> index_decode(:speckit_phase_attempt)
        |> Enum.sort_by(&attempt_order/1),
      escalations:
        :speckit_escalation
        |> Mnesia.index_read(f.run_key, :run_key)
        |> index_decode(:speckit_escalation)
        |> Enum.filter(&(&1.feature_id == f.feature_id)),
      remediation_attempts:
        :speckit_remediation_attempt
        |> Mnesia.index_read(f.key, :feature_key)
        |> index_decode(:speckit_remediation_attempt)
        |> Enum.sort_by(& &1.ordinal),
      clarify_rounds:
        :speckit_clarify_round
        |> Mnesia.index_read(f.run_key, :run_key)
        |> index_decode(:speckit_clarify_round)
        |> Enum.filter(&(&1.feature_id == f.feature_id))
        |> Enum.sort_by(& &1.round),
      checkpoint: read_one(:speckit_checkpoint, f.key)
    }
  end

  # `step` alone no longer totally orders a feature's attempts: the analyze
  # loop writes several under one step (`analyze` #1, `auto_remediation` #1,
  # `analyze` #2 …). `started_at` breaks the tie into true execution order
  # (US3 acceptance 1), as an integer — comparing `%DateTime{}` structs under
  # Erlang term order compares them as maps, which is not chronological.
  # 070: a later bugfix attempt starts again at step 1, so the attempt number orders first.
  # Rows with none keep step order: a pre-phase step (0) before every attempt, the closing
  # ones (describe) after them. For a spec-driven run this is the step order as before.
  defp attempt_order(attempt) do
    group = attempt.bugfix_attempt || if(attempt.step == 0, do: 0, else: :after_attempts)

    {group, attempt.step, started_at_unix(attempt.started_at), attempt.ordinal}
  end

  defp started_at_unix(%DateTime{} = at), do: DateTime.to_unix(at, :microsecond)
  defp started_at_unix(_absent), do: 0

  defp read_one(table, key) do
    case Mnesia.read(table, key) do
      [tuple] ->
        case Records.decode(table, tuple) do
          {:ok, record} -> record
          {:error, _} -> nil
        end

      [] ->
        nil
    end
  end

  defp index_read_decoded(table, value, attr) do
    table |> Mnesia.index_read(value, attr) |> index_decode(table)
  end

  defp index_decode(tuples, table) do
    Enum.flat_map(tuples, fn tuple ->
      case Records.decode(table, tuple) do
        {:ok, record} -> [record]
        {:error, _} -> []
      end
    end)
  end

  defp apply_filters(summaries, filters) do
    summaries
    |> filter_outcome(Keyword.get(filters, :outcome))
    |> filter_feature(Keyword.get(filters, :feature))
    |> filter_before(Keyword.get(filters, :before))
    |> limit(Keyword.get(filters, :limit))
  end

  defp filter_outcome(summaries, nil), do: summaries

  defp filter_outcome(summaries, outcome) when is_atom(outcome),
    do: filter_outcome(summaries, [outcome])

  defp filter_outcome(summaries, outcomes) when is_list(outcomes) do
    Enum.filter(summaries, &(Map.get(&1, :outcome) in outcomes))
  end

  defp filter_feature(summaries, nil), do: summaries

  defp filter_feature(summaries, feature_id) do
    Enum.filter(summaries, fn s ->
      Map.has_key?(Map.get(s, :feature_statuses, %{}), feature_id)
    end)
  end

  defp filter_before(summaries, nil), do: summaries
  defp filter_before(summaries, run_id), do: Enum.filter(summaries, &(&1.run_id < run_id))

  defp limit(summaries, nil), do: summaries
  defp limit(summaries, n), do: Enum.take(summaries, n)

  defp store_dir_bytes do
    dir = Config.store_dir()

    case File.ls(dir) do
      {:ok, entries} ->
        Enum.reduce(entries, 0, fn entry, acc ->
          case File.stat(Path.join(dir, entry)) do
            {:ok, %File.Stat{size: size}} -> acc + size
            _ -> acc
          end
        end)

      {:error, _} ->
        0
    end
  end
end
