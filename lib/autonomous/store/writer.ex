defmodule Autonomous.Store.Writer do
  @moduledoc """
  Internal write API (018, contracts/store-api.md § 3) — one transaction per
  durable boundary (contracts/schema.md § Transaction boundaries). Every
  function returns `:ok | {:error, reason}` (`open_run/2` returns
  `{:ok, run_id}`, `record_escalation/2` writes the row and returns `:ok`); an
  aborted transaction is reported to `Store.Health.record_failure/2` before
  the error is returned — no function raises into the caller (FR-010).
  """

  alias Autonomous.CredentialMask
  alias Autonomous.Store.{Health, Ids, Migrations, Mnesia, Records}

  @terminal_statuses [:done, :escalated, :halted, :failed, :ended_by_supersession]

  @type run_key :: {binary(), binary()}

  @doc """
  Open a new run for `repo_id` (R7 "run start" boundary, one transaction):
  bumps the per-repository sequence, supersedes any prior `:in_flight` run
  for the same repository — and marks that run's non-terminal features
  `:ended_by_supersession` — then writes the new `run`, `run_settings`, and
  every `feature_run` row (FR-023, FR-034, SC-012).
  """
  @spec open_run(binary(), %{
          required(:features) => [
            %{
              feature_id: binary(),
              slug: binary(),
              path: binary(),
              number: pos_integer(),
              group: :backlog | :ad_hoc,
              created_at: DateTime.t() | nil
            }
          ],
          required(:settings) => map(),
          required(:scope) => term(),
          required(:layout) => map(),
          optional(:sources) => %{binary() => binary()} | nil
        }) :: {:ok, binary()} | {:error, term()}
  def open_run(
        repo_id,
        %{features: features, settings: settings, scope: scope, layout: layout} = attrs
      )
      when is_binary(repo_id) do
    run_transaction(fn ->
      seq = next_seq!(repo_id)
      run_id = Ids.run_id(seq)
      run_key = Ids.run_key(repo_id, run_id)

      supersede_in_flight!(repo_id, run_id)

      now = DateTime.utc_now()

      write_masked(
        Records.encode(%Records.Run{
          key: run_key,
          repo_id: repo_id,
          run_id: run_id,
          state: :in_flight,
          outcome: nil,
          outcome_index: :in_flight,
          started_at: now,
          ended_at: nil,
          duration_ms: nil,
          spend_usd: 0.0,
          record_complete?: true,
          halt_reason: nil,
          stopped_by: nil,
          stopped_reason: nil,
          scope: scope,
          layout: layout,
          superseded_by: nil,
          schema_version: Migrations.current_version()
        })
      )

      write_masked(
        Records.encode(%Records.RunSettings{
          run_key: run_key,
          settings: settings,
          captured_at: now,
          sources: Map.get(attrs, :sources)
        })
      )

      Enum.each(features, fn f ->
        write_masked(
          Records.encode(%Records.FeatureRun{
            key: Ids.feature_key(repo_id, run_id, f.feature_id),
            run_key: run_key,
            feature_id: f.feature_id,
            slug: f.slug,
            path: f.path,
            number: f.number,
            group: f.group,
            created_at: f.created_at,
            status: :pending,
            terminal_reason: nil,
            worktree_path: nil,
            branch: nil,
            pr_description: nil,
            started_at: nil,
            ended_at: nil,
            spec_number: nil,
            attachments: attachment_records(f),
            issue: issue_record(f),
            workflow: workflow_record(f)
          })
        )
      end)

      {:ok, run_id}
    end)
  end

  @doc """
  Add features to an already-open run that its record never named (016 US3
  record-recovery's union rule), one transaction — each written exactly as
  `open_run/2` would (`status: :pending`), skipping any `feature_id` already
  present rather than overwriting it. Never used automatically; only via
  `Autonomous.recover_record/1`'s `:confirm` write.
  """
  @spec add_features(run_key(), [
          %{
            feature_id: binary(),
            slug: binary(),
            path: binary(),
            number: pos_integer(),
            group: :backlog | :ad_hoc,
            created_at: DateTime.t() | nil
          }
        ]) :: :ok | {:error, term()}
  def add_features({repo_id, run_id} = run_key, features) do
    run_transaction(fn ->
      Enum.each(features, fn f ->
        key = Ids.feature_key(repo_id, run_id, f.feature_id)

        case Mnesia.read(:speckit_feature_run, key, :write) do
          [] ->
            write_masked(
              Records.encode(%Records.FeatureRun{
                key: key,
                run_key: run_key,
                feature_id: f.feature_id,
                slug: f.slug,
                path: f.path,
                number: f.number,
                group: f.group,
                created_at: f.created_at,
                status: :pending,
                terminal_reason: nil,
                worktree_path: nil,
                branch: nil,
                pr_description: nil,
                started_at: nil,
                ended_at: nil,
                spec_number: nil,
                attachments: attachment_records(f),
                issue: issue_record(f),
                workflow: workflow_record(f)
              })
            )

          _ ->
            :ok
        end
      end)

      :ok
    end)
  end

  # 051: the issue link as a plain map (`nil`/absent ⇒ `nil`, "no issue").
  defp issue_record(f) do
    case Map.get(f, :issue) do
      %Autonomous.Issue.Link{} = l -> Autonomous.Issue.Link.to_record(l)
      %{} = m -> m
      _ -> nil
    end
  end

  # 070: only the bugfix kind is stored; `nil` reads as `:sdd`.
  defp workflow_record(f) do
    case Map.get(f, :workflow) do
      :bugfix -> :bugfix
      _ -> nil
    end
  end

  # 047: the manifest as plain maps (`nil`/absent ⇒ `[]`, "no attachments").
  defp attachment_records(f) do
    f
    |> Map.get(:attachments)
    |> List.wrap()
    |> Enum.map(fn
      %Autonomous.Attachment{} = a -> Autonomous.Attachment.to_record(a)
      %{} = m -> m
    end)
  end

  @doc """
  Record one finished phase attempt (R7 "phase attempt end" boundary, one
  transaction): the `phase_attempt` row, its `cost_entry` (if `:cost` is
  given), the feature's `checkpoint` — superseded in place (if `:checkpoint`
  is given) — and the `transcript` (if `:transcript` is given), keyed
  identically to the phase attempt so neither can be separated from the other
  (FR-035).
  """
  @spec record_phase_attempt(run_key(), %{
          required(:attempt) => map(),
          optional(:cost) => %{amount_usd: float(), kind: :actual | :estimate} | nil,
          optional(:checkpoint) => map() | nil,
          optional(:transcript) => binary() | nil,
          optional(:advanced_with_findings) => map() | nil,
          optional(:bugfix_outcome) => map() | nil,
          optional(:verify_after_merge) => map() | nil
        }) :: :ok | {:error, term()}
  def record_phase_attempt({repo_id, run_id} = run_key, %{attempt: attempt} = payload) do
    run_transaction(fn ->
      attempt_id =
        Ids.attempt_id(repo_id, run_id, attempt.feature_id, attempt.phase, attempt.ordinal)

      feature_key = Ids.feature_key(repo_id, run_id, attempt.feature_id)

      write_masked(
        Records.encode(%Records.PhaseAttempt{
          attempt_id: attempt_id,
          run_key: run_key,
          feature_key: feature_key,
          phase: attempt.phase,
          ordinal: attempt.ordinal,
          step: attempt.step,
          label: attempt.label,
          started_at: attempt.started_at,
          ended_at: attempt.ended_at,
          duration_ms: attempt.duration_ms,
          outcome: attempt.outcome,
          model: attempt.model,
          cost_usd: attempt.cost_usd,
          cost_kind: attempt.cost_kind,
          substep: Map.get(attempt, :substep),
          session_id: Map.get(attempt, :session_id),
          error: Map.get(attempt, :error),
          conversations: Map.get(attempt, :conversations, []),
          harness: Map.get(attempt, :harness),
          bugfix_attempt: Map.get(attempt, :bugfix_attempt)
        })
      )

      write_cost_entry(attempt_id, run_key, Map.get(payload, :cost))
      write_checkpoint(run_key, feature_key, Map.get(payload, :checkpoint))
      write_transcript(attempt_id, Map.get(payload, :transcript))
      write_advanced_with_findings(feature_key, Map.get(payload, :advanced_with_findings))
      write_bugfix_outcome(feature_key, Map.get(payload, :bugfix_outcome))
      write_verify_after_merge(feature_key, Map.get(payload, :verify_after_merge))

      :ok
    end)
  end

  @doc """
  Record one bounded-loop remediation attempt (R7 "remediation attempt end"
  boundary, one transaction): the corrective step's own `phase_attempt`
  (`phase: :auto_remediation` — distinct from the pre-phase `:remediation`
  step's own attempt-1 row, so the two never collide on the same attempt_id),
  the `remediation_attempt` row referencing it, its `cost_entry`, and
  `transcript` — all keyed off that same phase attempt.
  """
  @spec record_remediation_attempt(run_key(), %{
          required(:remediation) => map(),
          required(:phase_attempt) => map(),
          optional(:cost) => %{amount_usd: float(), kind: :actual | :estimate} | nil,
          optional(:transcript) => binary() | nil
        }) :: :ok | {:error, term()}
  def record_remediation_attempt(
        {repo_id, run_id} = run_key,
        %{remediation: r, phase_attempt: pa} = payload
      ) do
    run_transaction(fn ->
      feature_key = Ids.feature_key(repo_id, run_id, r.feature_id)
      attempt_id = Ids.attempt_id(repo_id, run_id, r.feature_id, :auto_remediation, r.ordinal)

      write_masked(
        Records.encode(%Records.PhaseAttempt{
          attempt_id: attempt_id,
          run_key: run_key,
          feature_key: feature_key,
          phase: :auto_remediation,
          ordinal: r.ordinal,
          step: pa.step,
          label: pa.label,
          started_at: pa.started_at,
          ended_at: pa.ended_at,
          duration_ms: pa.duration_ms,
          outcome: pa.outcome,
          model: pa.model,
          cost_usd: pa.cost_usd,
          cost_kind: pa.cost_kind,
          substep: Map.get(pa, :substep),
          session_id: Map.get(pa, :session_id),
          error: Map.get(pa, :error),
          conversations: Map.get(pa, :conversations, []),
          harness: Map.get(pa, :harness)
        })
      )

      write_masked(
        Records.encode(%Records.RemediationAttempt{
          id: Ids.ordinal_id(repo_id, run_id, r.feature_id, r.ordinal),
          run_key: run_key,
          feature_key: feature_key,
          ordinal: r.ordinal,
          findings: r.findings,
          max_severity: r.max_severity,
          outcome: r.outcome,
          cost_usd: r.cost_usd,
          attempt_limit: r.attempt_limit,
          threshold: r.threshold,
          model: r.model,
          attempt_id: attempt_id
        })
      )

      write_cost_entry(attempt_id, run_key, Map.get(payload, :cost))
      write_transcript(attempt_id, Map.get(payload, :transcript))

      :ok
    end)
  end

  @doc """
  Write one feature's checkpoint on its own, for the single boundary where the
  phase attempt it belongs to was already committed by an earlier transaction:
  the analyze loop's failure/drain paths, where `AnalyzeRunner` recorded the
  analyze run before the corrective step ran. Every other boundary MUST go
  through `record_phase_attempt/2`, which writes the attempt and its checkpoint
  together (FR-006) — this function does not weaken that, because the attempt
  this checkpoint refers to is already durable when it is called.
  """
  @spec record_checkpoint(run_key(), binary(), map()) :: :ok | {:error, term()}
  def record_checkpoint({repo_id, run_id} = run_key, feature_id, checkpoint) do
    run_transaction(fn ->
      write_checkpoint(run_key, Ids.feature_key(repo_id, run_id, feature_id), checkpoint)
      :ok
    end)
  end

  @doc """
  Record that a feature has started executing ("feature start" boundary, one
  transaction): `status: :running`, `started_at` stamped on its first start
  only (a resume continues the same feature, it does not restart its clock),
  and the previous attempt's `terminal_reason`/`ended_at` cleared — a resumed
  feature is running again, not still escalated.

  Written by `FeatureRunner` the moment it takes a feature, so the record
  alone distinguishes a feature that is executing from one that never
  released. Without it every store-backed reader (`run_detail/1`, the
  console's run view, `Recovery.store_recorded_status/1`) had to either infer
  the transition from checkpoint/attempt rows or keep showing the stale
  pre-start status until the next terminal write landed.
  """
  @spec record_feature_started(run_key(), binary()) :: :ok | {:error, term()}
  def record_feature_started({repo_id, run_id}, feature_id) do
    run_transaction(fn ->
      feature_key = Ids.feature_key(repo_id, run_id, feature_id)

      case Mnesia.read(:speckit_feature_run, feature_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_feature_run, tuple) do
            {:ok, feature} ->
              write_masked(
                Records.encode(%{
                  feature
                  | status: :running,
                    terminal_reason: nil,
                    started_at: feature.started_at || DateTime.utc_now(),
                    ended_at: nil
                })
              )

              :ok

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, feature_key})
      end
    end)
  end

  @doc """
  Record a feature's terminal status (R7 "feature terminal" boundary, one
  transaction): the `feature_run` status/reason/`ended_at`, and — only on
  `:done` — deletes the feature's `checkpoint` (a `:done` feature is never
  resumed). `opts[:pr_description]` (`%{pr_title:, pr_body:}` or `nil`) is
  written in the same transaction — the store's replacement for the deleted
  `Describe.write_pr/3`; omitted/`nil` leaves the field unchanged.
  """
  @spec record_feature_terminal(run_key(), binary(), atom(), term(), keyword()) ::
          :ok | {:error, term()}
  def record_feature_terminal(run_key, feature_id, status, reason, opts \\ [])

  def record_feature_terminal({repo_id, run_id}, feature_id, status, reason, opts)
      when status in @terminal_statuses do
    run_transaction(fn ->
      feature_key = Ids.feature_key(repo_id, run_id, feature_id)

      case Mnesia.read(:speckit_feature_run, feature_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_feature_run, tuple) do
            {:ok, feature} ->
              updated = %{
                feature
                | status: status,
                  terminal_reason: reason,
                  ended_at: DateTime.utc_now(),
                  pr_description: Keyword.get(opts, :pr_description) || feature.pr_description
              }

              write_masked(Records.encode(updated))
              if status == :done, do: Mnesia.delete(:speckit_checkpoint, feature_key)
              :ok

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, feature_key})
      end
    end)
  end

  @doc """
  Record the URL `gh pr create` returned for a published feature, one
  transaction. Separate from `record_feature_terminal/5` because publishing
  happens *after* the feature is already `:done` — the branch has to be pushed
  before there is anything to open a PR against. Best-effort by construction:
  a publish failure never fails the run, so a `:done` feature legitimately has
  a `nil` `pr_url` and callers must render that state rather than assume one.
  """
  @spec record_pr_url(run_key(), binary(), binary()) :: :ok | {:error, term()}
  def record_pr_url({repo_id, run_id}, feature_id, url) when is_binary(url) do
    run_transaction(fn ->
      feature_key = Ids.feature_key(repo_id, run_id, feature_id)

      case Mnesia.read(:speckit_feature_run, feature_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_feature_run, tuple) do
            {:ok, feature} ->
              write_masked(Records.encode(%{feature | pr_url: url}))
              :ok

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, feature_key})
      end
    end)
  end

  @doc """
  Record a feature's allocated spec number (FR-004), one transaction, once —
  before its worktree exists. `{:error, {:absent, key}}` when the row does not
  exist; `{:error, {:already_allocated, feature_id, n}}` when `spec_number` is
  already non-nil, since a second allocation is an abort, never an overwrite.
  """
  @spec record_spec_number(run_key(), binary(), pos_integer()) :: :ok | {:error, term()}
  def record_spec_number({repo_id, run_id}, feature_id, n) when is_integer(n) and n > 0 do
    run_transaction(fn ->
      feature_key = Ids.feature_key(repo_id, run_id, feature_id)

      case Mnesia.read(:speckit_feature_run, feature_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_feature_run, tuple) do
            {:ok, %Records.FeatureRun{spec_number: nil} = feature} ->
              write_masked(Records.encode(%{feature | spec_number: n}))
              :ok

            {:ok, %Records.FeatureRun{spec_number: existing}} ->
              Mnesia.abort({:already_allocated, feature_id, existing})

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, feature_key})
      end
    end)
  end

  @doc """
  Open an interactive-clarify round (029, data-model.md), one transaction:
  writes the feature's `status: :awaiting_answers` and a new
  `speckit_clarify_round` row with `outcome: :open`, `deadline_at` derived
  from `round_info.answer_timeout_s`. `seq` is monotonic per
  `{run_key, feature_id}` across invocations (existing rows are never
  deleted, so counting them is enough — same technique as
  `next_escalation_ordinal/2`). Returns the opened round's `seq` so the
  caller (`FeatureRunner`) can address it in `answer_round/3`/`close_round/3`.

  `round_info` is `%{round:, max_rounds:, questions_raw:, questions:,
  answer_timeout_s:}`.
  """
  @spec record_feature_awaiting(run_key(), binary(), map()) ::
          {:ok, pos_integer()} | {:error, term()}
  def record_feature_awaiting({repo_id, run_id} = run_key, feature_id, round_info) do
    run_transaction(fn ->
      feature_key = Ids.feature_key(repo_id, run_id, feature_id)

      case Mnesia.read(:speckit_feature_run, feature_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_feature_run, tuple) do
            {:ok, feature} ->
              write_masked(Records.encode(%{feature | status: :awaiting_answers}))

              seq = next_clarify_seq(run_key, feature_id)
              started_at = DateTime.utc_now()
              deadline_at = DateTime.add(started_at, round_info.answer_timeout_s, :second)

              write_masked(
                Records.encode(%Records.ClarifyRound{
                  key: Ids.ordinal_id(repo_id, run_id, feature_id, seq),
                  run_key: run_key,
                  feature_id: feature_id,
                  seq: seq,
                  round: round_info.round,
                  max_rounds: round_info.max_rounds,
                  questions_raw: round_info.questions_raw,
                  questions: normalize_questions(round_info.questions),
                  started_at: started_at,
                  deadline_at: deadline_at,
                  outcome: :open,
                  answers: nil,
                  answered_at: nil,
                  answered_via: nil,
                  applied_at: nil,
                  closed_at: nil
                })
              )

              seq

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, feature_key})
      end
    end)
    |> case do
      {:error, _reason} = error -> error
      seq -> {:ok, seq}
    end
  end

  @doc """
  Set a feature back to `:running` after its interactive-clarify round is
  answered (029), one transaction. Does not touch the round row itself —
  callers write `outcome: :answered` via `answer_round/3` first.
  """
  @spec record_feature_resumed(run_key(), binary()) :: :ok | {:error, term()}
  def record_feature_resumed({repo_id, run_id}, feature_id) do
    run_transaction(fn ->
      feature_key = Ids.feature_key(repo_id, run_id, feature_id)

      case Mnesia.read(:speckit_feature_run, feature_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_feature_run, tuple) do
            {:ok, feature} ->
              write_masked(Records.encode(%{feature | status: :running}))
              :ok

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, feature_key})
      end
    end)
  end

  @doc """
  Commit an operator answer to an open interactive-clarify round (029,
  research.md R3), one guarded transaction: accepts only when the row is
  `outcome: :open`, the submitted `seq` matches the row's `seq`, and
  `now < deadline_at`. `payload` is `%{seq:, answers:, answered_via:}`
  (`answers` is an `InteractiveClarify.AnswerSet.answers` map). Any other
  state — already `:answered`/`:timed_out`/`:breaker`/`:drained`/
  `:interrupted`, or a submission past the deadline — returns
  `{:error, {:stale_round, current}}` and writes nothing (SC-006).
  """
  @spec answer_round(run_key(), binary(), map()) ::
          :ok | {:error, {:stale_round, atom()}} | {:error, term()}
  def answer_round({repo_id, run_id}, feature_id, %{seq: seq} = payload) do
    run_transaction(fn ->
      round_key = Ids.ordinal_id(repo_id, run_id, feature_id, seq)

      case Mnesia.read(:speckit_clarify_round, round_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_clarify_round, tuple) do
            {:ok, %Records.ClarifyRound{outcome: :open, deadline_at: deadline_at} = round} ->
              now = DateTime.utc_now()

              if DateTime.compare(now, deadline_at) == :lt do
                write_masked(
                  Records.encode(%{
                    round
                    | outcome: :answered,
                      answers: payload.answers,
                      answered_at: now,
                      answered_via: Map.get(payload, :answered_via)
                  })
                )

                :ok
              else
                Mnesia.abort({:stale_round, :timed_out})
              end

            {:ok, %Records.ClarifyRound{outcome: current}} ->
              Mnesia.abort({:stale_round, current})

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, round_key})
      end
    end)
  end

  @doc """
  Close an interactive-clarify round on any non-answer exit (029, research.md
  R3/R5), one guarded transaction: flips the row out of `outcome: :open` to
  `payload.outcome` (`:timed_out | :drained | :interrupted`; `:breaker` is
  still accepted for pre-039 rows, but nothing new writes it).
  Fails, and writes nothing, when the row is already out of `:open` (an
  answer won the race).
  """
  @spec close_round(run_key(), binary(), map()) ::
          :ok | {:error, {:stale_round, atom()}} | {:error, term()}
  def close_round({repo_id, run_id}, feature_id, %{seq: seq, outcome: outcome})
      when outcome in [:timed_out, :breaker, :drained, :interrupted] do
    run_transaction(fn ->
      round_key = Ids.ordinal_id(repo_id, run_id, feature_id, seq)

      case Mnesia.read(:speckit_clarify_round, round_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_clarify_round, tuple) do
            {:ok, %Records.ClarifyRound{outcome: :open} = round} ->
              write_masked(
                Records.encode(%{round | outcome: outcome, closed_at: DateTime.utc_now()})
              )

              :ok

            {:ok, %Records.ClarifyRound{outcome: current}} ->
              Mnesia.abort({:stale_round, current})

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, round_key})
      end
    end)
  end

  @doc """
  Mark an answered round's answers as consumed by the clarify re-run (029),
  one transaction. Idempotent: a second call for the same `round_key` leaves
  the first `applied_at` untouched.
  """
  @spec mark_round_applied(Autonomous.Store.Ids.ordinal_id(), DateTime.t()) ::
          :ok | {:error, term()}
  def mark_round_applied(round_key, applied_at \\ DateTime.utc_now()) do
    run_transaction(fn ->
      case Mnesia.read(:speckit_clarify_round, round_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_clarify_round, tuple) do
            {:ok, round} ->
              write_masked(Records.encode(%{round | applied_at: round.applied_at || applied_at}))
              :ok

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, round_key})
      end
    end)
  end

  @doc """
  Reconcile a persisted `:awaiting_answers` feature with no live worker into
  an escalation on restart (029, research.md R12), one transaction: the
  feature's own open round (if any) → `:interrupted`, the feature →
  `:escalated` with reason `{:needs_human, :restart}`, and the escalation
  recorded — the questions stay on the round row rather than being lost.
  """
  @spec reconcile_awaiting_answers(run_key(), binary()) :: :ok | {:error, term()}
  def reconcile_awaiting_answers({repo_id, run_id} = run_key, feature_id) do
    run_transaction(fn ->
      feature_key = Ids.feature_key(repo_id, run_id, feature_id)

      case Mnesia.read(:speckit_feature_run, feature_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_feature_run, tuple) do
            {:ok, feature} ->
              questions_raw = close_open_round(run_key, feature_id)

              write_masked(
                Records.encode(%{
                  feature
                  | status: :escalated,
                    terminal_reason: {:needs_human, :restart},
                    ended_at: DateTime.utc_now()
                })
              )

              ordinal = next_escalation_ordinal(run_key, feature_id)

              write_masked(
                Records.encode(%Records.Escalation{
                  id: Ids.ordinal_id(repo_id, run_id, feature_id, ordinal),
                  run_key: run_key,
                  feature_id: feature_id,
                  kind: :escalated,
                  phase: :clarify,
                  severity: nil,
                  reason: {:needs_human, :restart},
                  evidence: %{questions: questions_raw},
                  raised_at: DateTime.utc_now(),
                  resolution: nil
                })
              )

              :ok

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, feature_key})
      end
    end)
  end

  defp close_open_round(run_key, feature_id) do
    :speckit_clarify_round
    |> Mnesia.index_read(run_key, :run_key)
    |> Enum.find_value(fn tuple ->
      case Records.decode(:speckit_clarify_round, tuple) do
        {:ok, %Records.ClarifyRound{feature_id: ^feature_id, outcome: :open} = round} -> round
        _ -> nil
      end
    end)
    |> case do
      nil ->
        nil

      %Records.ClarifyRound{} = round ->
        write_masked(
          Records.encode(%{round | outcome: :interrupted, closed_at: DateTime.utc_now()})
        )

        round.questions_raw
    end
  end

  @doc """
  Record an escalation or halt (FR-025), one transaction. `escalation` is
  `%{feature_id:, kind:, phase:, reason:, evidence:, severity: (optional)}`.
  """
  @spec record_escalation(run_key(), map()) :: :ok | {:error, term()}
  def record_escalation({repo_id, run_id} = run_key, escalation) do
    run_transaction(fn ->
      ordinal = next_escalation_ordinal(run_key, escalation.feature_id)

      write_masked(
        Records.encode(%Records.Escalation{
          id: Ids.ordinal_id(repo_id, run_id, escalation.feature_id, ordinal),
          run_key: run_key,
          feature_id: escalation.feature_id,
          kind: escalation.kind,
          phase: escalation.phase,
          severity: Map.get(escalation, :severity),
          reason: escalation.reason,
          evidence: escalation.evidence,
          raised_at: DateTime.utc_now(),
          resolution: nil
        })
      )

      :ok
    end)
  end

  @doc "Record a resolution against an existing escalation (FR-026). Never deletes the row."
  @spec resolve_escalation(tuple(), map()) :: :ok | {:error, term()}
  def resolve_escalation(escalation_id, resolution) do
    run_transaction(fn ->
      case Mnesia.read(:speckit_escalation, escalation_id, :write) do
        [tuple] ->
          case Records.decode(:speckit_escalation, tuple) do
            {:ok, escalation} ->
              write_masked(Records.encode(%{escalation | resolution: resolution}))
              :ok

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, escalation_id})
      end
    end)
  end

  @doc "Record a live-config amendment (FR-027), one transaction. `changes` is changed keys only, old -> new."
  @spec record_settings_amendment(run_key(), map(), term()) :: :ok | {:error, term()}
  def record_settings_amendment({repo_id, run_id} = run_key, changes, effective_after) do
    run_transaction(fn ->
      ordinal = next_amendment_ordinal(run_key)

      write_masked(
        Records.encode(%Records.SettingsAmendment{
          id: Ids.amendment_id(repo_id, run_id, ordinal),
          run_key: run_key,
          ordinal: ordinal,
          changes: changes,
          effective_at: DateTime.utc_now(),
          effective_after: effective_after
        })
      )

      :ok
    end)
  end

  @doc """
  Park an in-flight run at the feature that broke the chain (FR-017, FR-019),
  one transaction: `:in_flight -> :parked`. `status` is the stopping feature's
  own terminal status — already durable on its `feature_run` row — so it is
  not duplicated onto the run record; only `stopped_by` (the feature id) and
  `stopped_reason` are written.
  """
  @spec park_run(run_key(), %{stopped_by: binary(), status: atom(), reason: term()}) ::
          :ok | {:error, term()}
  def park_run(run_key, %{stopped_by: stopped_by, reason: reason}) do
    run_transaction(fn ->
      case Mnesia.read(:speckit_run, run_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_run, tuple) do
            {:ok, %Records.Run{state: :in_flight} = run} ->
              write_masked(
                Records.encode(%{
                  run
                  | state: :parked,
                    stopped_by: stopped_by,
                    stopped_reason: reason
                })
              )

              :ok

            {:ok, _not_in_flight} ->
              Mnesia.abort(:not_in_flight)

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, run_key})
      end
    end)
  end

  @doc """
  Record where a resumed run's settings came from (feature 059, contracts/store-schema-v11.md):
  merges `updates` (string key => label) into the run's `sources`, one transaction. Keys not in
  `updates` keep their stored entry; `settings` is never rewritten. A missing settings row aborts
  `{:absent, run_key}`.
  """
  @spec record_resume_sources(run_key(), %{binary() => binary()}) :: :ok | {:error, term()}
  def record_resume_sources(run_key, updates) when is_map(updates) do
    run_transaction(fn ->
      case Mnesia.read(:speckit_run_settings, run_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_run_settings, tuple) do
            {:ok, %Records.RunSettings{} = row} ->
              write_masked(
                Records.encode(%{row | sources: Map.merge(row.sources || %{}, updates)})
              )

              :ok

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, run_key})
      end
    end)
  end

  @doc """
  Put a run's `sources` back exactly as `sources` (including `nil`) — the undo of
  `record_resume_sources/2` when the continue it belonged to fails to start (feature 035's
  field-for-field re-park).
  """
  @spec replace_sources(run_key(), map() | nil) :: :ok | {:error, term()}
  def replace_sources(run_key, sources) do
    run_transaction(fn ->
      case Mnesia.read(:speckit_run_settings, run_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_run_settings, tuple) do
            {:ok, %Records.RunSettings{} = row} ->
              write_masked(Records.encode(%{row | sources: sources}))
              :ok

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, run_key})
      end
    end)
  end

  @doc """
  Resume a parked run (FR-019a), one transaction: `:parked -> :in_flight`,
  clearing `stopped_by`/`stopped_reason` — the same `run_id` continues rather
  than a new run opening.
  """
  @spec continue_run(run_key()) :: :ok | {:error, :not_parked} | {:error, term()}
  def continue_run(run_key) do
    run_transaction(fn ->
      case Mnesia.read(:speckit_run, run_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_run, tuple) do
            {:ok, %Records.Run{state: :parked} = run} ->
              write_masked(
                Records.encode(%{
                  run
                  | state: :in_flight,
                    stopped_by: nil,
                    stopped_reason: nil,
                    continue_restore_failure: nil
                })
              )

              :ok

            {:ok, _not_parked} ->
              Mnesia.abort(:not_parked)

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, run_key})
      end
    end)
  end

  @doc """
  Undo a continue whose start failed (035), one transaction: `:in_flight ->
  :parked`, restoring the `stopped_by`/`stopped_reason` the run was parked
  with. Aborts `:not_in_flight` for any other state, so it can never re-park a
  completed or superseded run.
  """
  @spec repark_run(run_key(), %{stopped_by: binary(), stopped_reason: term()}) ::
          :ok | {:error, :not_in_flight} | {:error, term()}
  def repark_run(run_key, %{stopped_by: stopped_by, stopped_reason: stopped_reason}) do
    run_transaction(fn ->
      case Mnesia.read(:speckit_run, run_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_run, tuple) do
            {:ok, %Records.Run{state: :in_flight} = run} ->
              write_masked(
                Records.encode(%{
                  run
                  | state: :parked,
                    stopped_by: stopped_by,
                    stopped_reason: stopped_reason
                })
              )

              :ok

            {:ok, _not_in_flight} ->
              Mnesia.abort(:not_in_flight)

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, run_key})
      end
    end)
  end

  @doc """
  Record that a refused continue could not re-park its run (035, FR-009), one
  transaction. Changes no field but `continue_restore_failure`.
  """
  @spec annotate_continue_restore_failure(run_key(), %{
          refusal: String.t(),
          restore_error: String.t(),
          at: DateTime.t()
        }) :: :ok | {:error, term()}
  def annotate_continue_restore_failure(run_key, %{} = annotation),
    do: set_continue_restore_failure(run_key, annotation, :annotate)

  @doc """
  Clear the restore-failure annotation (035). Skips the write when the field
  is already `nil`, so the success path of every run start adds no store write.
  """
  @spec clear_continue_restore_failure(run_key()) :: :ok | {:error, term()}
  def clear_continue_restore_failure(run_key),
    do: set_continue_restore_failure(run_key, nil, :clear)

  defp set_continue_restore_failure(run_key, value, mode) do
    run_transaction(fn ->
      case Mnesia.read(:speckit_run, run_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_run, tuple) do
            {:ok, %Records.Run{continue_restore_failure: nil}} when mode == :clear ->
              :ok

            {:ok, run} ->
              write_masked(Records.encode(%{run | continue_restore_failure: value}))
              :ok

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, run_key})
      end
    end)
  end

  @doc """
  Deliberately end a parked run (FR-019b), one transaction: `:parked ->
  :completed`, `outcome: :ended_by_operator`, every still-`:pending` feature
  written `:never_started` — so a closed-out record is never momentarily
  self-inconsistent. `stopped_by`/`stopped_reason` are retained, not cleared.
  """
  @spec end_run(run_key(), keyword()) :: :ok | {:error, :not_parked} | {:error, term()}
  def end_run(run_key, opts \\ []) do
    run_transaction(fn ->
      case Mnesia.read(:speckit_run, run_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_run, tuple) do
            {:ok, %Records.Run{state: :parked} = run} ->
              now = DateTime.utc_now()

              updated = %{
                run
                | state: :completed,
                  outcome: :ended_by_operator,
                  outcome_index: :ended_by_operator,
                  ended_at: now,
                  duration_ms: DateTime.diff(now, run.started_at, :millisecond),
                  spend_usd: Keyword.get(opts, :spend_usd, run.spend_usd),
                  record_complete?: Keyword.get(opts, :record_complete?, true),
                  continue_restore_failure: nil
              }

              write_masked(Records.encode(updated))
              mark_pending_never_started!(run_key)
              :ok

            {:ok, _not_parked} ->
              Mnesia.abort(:not_parked)

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, run_key})
      end
    end)
  end

  @doc "Close a drained run with its final `outcome` (R7 \"run drained\" boundary, one transaction)."
  @spec close_run(run_key(), atom(), keyword()) :: :ok | {:error, term()}
  def close_run(run_key, outcome, opts \\ []) do
    run_transaction(fn ->
      case Mnesia.read(:speckit_run, run_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_run, tuple) do
            {:ok, run} ->
              now = DateTime.utc_now()

              updated = %{
                run
                | state: :completed,
                  outcome: outcome,
                  outcome_index: outcome,
                  ended_at: now,
                  duration_ms: DateTime.diff(now, run.started_at, :millisecond),
                  spend_usd: Keyword.get(opts, :spend_usd, run.spend_usd),
                  record_complete?: Keyword.get(opts, :record_complete?, true)
              }

              write_masked(Records.encode(updated))
              :ok

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, run_key})
      end
    end)
  end

  @doc """
  Delete every row of `run_key` across all twelve tables, one transaction
  (FR-031a, contracts/capacity-and-prune.md § Prune). The caller
  (`Autonomous.prune/1`, via `Store.Prune.plan/3`) has already
  established the run is neither `:in_flight` nor resumable before calling
  this — an in-flight or resumable run is never passed here. Transcripts have
  no direct `run_key` index; they are reached through the run's
  `phase_attempt` rows, which share the same `attempt_id` (FR-035 — a
  transcript is never pruned out of step with the attempt it belongs to).
  """
  @spec prune_run(run_key()) :: :ok | {:error, term()}
  def prune_run(run_key) do
    result =
      run_transaction(fn ->
        attempts = Mnesia.index_read(:speckit_phase_attempt, run_key, :run_key)
        attempt_ids = Enum.map(attempts, &elem(&1, 1))
        files = conversation_files(run_key, attempts)

        delete_by_index(:speckit_settings_amendment, run_key)
        delete_by_index(:speckit_feature_run, run_key)
        delete_by_index(:speckit_phase_attempt, run_key)
        delete_by_index(:speckit_checkpoint, run_key)
        delete_by_index(:speckit_escalation, run_key)
        delete_by_index(:speckit_remediation_attempt, run_key)
        delete_by_index(:speckit_cost_entry, run_key)
        Enum.each(attempt_ids, &Mnesia.delete(:speckit_transcript, &1))
        Mnesia.delete(:speckit_run_settings, run_key)
        Mnesia.delete(:speckit_run, run_key)

        {:pruned, files}
      end)

    case result do
      {:pruned, files} ->
        # Feature 040: conversation files go only after the commit, so a failed
        # transaction never leaves attempts pointing at deleted files.
        Enum.each(files, &File.rm/1)
        :ok

      other ->
        other
    end
  end

  # Absolute paths of every conversation file the run's attempts reference.
  defp conversation_files(run_key, attempts) do
    root =
      with [tuple] <- Mnesia.read(:speckit_run, run_key, :read),
           {:ok, run} <- Records.decode(:speckit_run, tuple),
           %{transcript_root: root} when is_binary(root) <- run.layout do
        root
      else
        _ -> nil
      end

    if root do
      for tuple <- attempts,
          {:ok, %Records.PhaseAttempt{conversations: refs}} <-
            [Records.decode(:speckit_phase_attempt, tuple)],
          is_list(refs),
          %{path: path} when is_binary(path) <- refs,
          do: Path.join(root, path)
    else
      []
    end
  end

  @doc """
  Flag a run's record incomplete after a persistence-failure drain (FR-010,
  FR-010a) — one transaction, best-effort: if this write itself fails, the run
  stays `:in_flight` with its last successful `updated_at`, which is itself
  the incompleteness signal `resumable/1` reports as `gap_possible?: true`.
  """
  @spec flag_record_incomplete(run_key(), term()) :: :ok | {:error, term()}
  def flag_record_incomplete(run_key, halt_reason) do
    run_transaction(fn ->
      case Mnesia.read(:speckit_run, run_key, :write) do
        [tuple] ->
          case Records.decode(:speckit_run, tuple) do
            {:ok, run} ->
              write_masked(
                Records.encode(%{run | record_complete?: false, halt_reason: halt_reason})
              )

              :ok

            {:error, damaged} ->
              Mnesia.abort(damaged)
          end

        [] ->
          Mnesia.abort({:absent, run_key})
      end
    end)
  end

  # ---- internal ------------------------------------------------------------

  defp run_transaction(fun) do
    case Mnesia.transaction(fun) do
      {:ok, result} ->
        result

      {:error, reason} ->
        Health.record_failure(reason)
        :telemetry.execute([:speckit, :store, :write_failed], %{}, %{reason: reason})
        {:error, reason}
    end
  end

  # The counter alone is not trusted: its row is written once per run, so one
  # write lost on disk (`Store.LossMonitor`) hands out an id that is already
  # taken, and `open_run/2` would then overwrite a finished run. The run rows
  # themselves are the second source; the higher of the two wins.
  defp next_seq!(repo_id) do
    {counter, origin, local_path} =
      case Mnesia.read(:speckit_seq, repo_id, :write) do
        [{:speckit_seq, ^repo_id, next_seq, origin, local_path}] -> {next_seq, origin, local_path}
        [] -> {1, nil, nil}
      end

    seq = max(counter, last_run_seq(repo_id) + 1)
    write_masked({:speckit_seq, repo_id, seq + 1, origin, local_path})
    seq
  end

  defp last_run_seq(repo_id) do
    :speckit_run
    |> Mnesia.index_read(repo_id, :repo_id)
    |> Enum.map(fn row ->
      {^repo_id, run_id} = elem(row, 1)
      Ids.run_seq(run_id)
    end)
    |> Enum.max(fn -> 0 end)
  end

  # Aborts rather than superseding when the repository has a `:parked` run —
  # a parked run is never superseded automatically (FR-020a, FR-020b, SC-009).
  # Checked inside the same transaction `open_run/2` runs in, so the refusal
  # is race-free rather than best-effort.
  defp supersede_in_flight!(repo_id, new_run_id) do
    case parked_run_for(repo_id) do
      nil ->
        :speckit_run
        |> Mnesia.index_read(repo_id, :repo_id)
        |> Enum.each(fn tuple ->
          case Records.decode(:speckit_run, tuple) do
            {:ok, %Records.Run{state: :in_flight} = run} -> supersede_run!(run, new_run_id)
            _ -> :ok
          end
        end)

      %Records.Run{run_id: parked_run_id} ->
        Mnesia.abort({:parked_run, parked_run_id})
    end
  end

  defp parked_run_for(repo_id) do
    :speckit_run
    |> Mnesia.index_read(repo_id, :repo_id)
    |> Enum.find_value(fn tuple ->
      case Records.decode(:speckit_run, tuple) do
        {:ok, %Records.Run{state: :parked} = run} -> run
        _ -> nil
      end
    end)
  end

  defp mark_pending_never_started!(run_key) do
    :speckit_feature_run
    |> Mnesia.index_read(run_key, :run_key)
    |> Enum.each(fn tuple ->
      case Records.decode(:speckit_feature_run, tuple) do
        {:ok, %Records.FeatureRun{status: :pending} = feature} ->
          write_masked(Records.encode(%{feature | status: :never_started}))

        _ ->
          :ok
      end
    end)

    :ok
  end

  defp supersede_run!(%Records.Run{} = run, new_run_id) do
    write_masked(Records.encode(%{run | state: :superseded, superseded_by: new_run_id}))

    :speckit_feature_run
    |> Mnesia.index_read(run.key, :run_key)
    |> Enum.each(fn tuple ->
      case Records.decode(:speckit_feature_run, tuple) do
        {:ok, %Records.FeatureRun{status: status} = feature}
        when status not in @terminal_statuses ->
          write_masked(
            Records.encode(%{
              feature
              | status: :ended_by_supersession,
                ended_at: DateTime.utc_now()
            })
          )

        _ ->
          :ok
      end
    end)
  end

  defp write_cost_entry(_id, _run_key, nil), do: :ok

  defp write_cost_entry(id, run_key, %{amount_usd: amount, kind: kind}) do
    write_masked(
      Records.encode(%Records.CostEntry{
        id: id,
        run_key: run_key,
        amount_usd: amount,
        kind: kind,
        recorded_at: DateTime.utc_now()
      })
    )
  end

  defp write_checkpoint(_run_key, _feature_key, nil), do: :ok

  defp write_checkpoint(run_key, feature_key, checkpoint) do
    write_masked(
      Records.encode(%Records.Checkpoint{
        key: feature_key,
        run_key: run_key,
        phase: checkpoint.phase,
        last_completed_phase: checkpoint.last_completed_phase,
        status: checkpoint.status,
        reason: Map.get(checkpoint, :reason),
        session_id: Map.get(checkpoint, :session_id),
        implement_chunk: Map.get(checkpoint, :implement_chunk),
        analyze_remediation: Map.get(checkpoint, :analyze_remediation),
        updated_at: DateTime.utc_now(),
        bugfix_attempt: Map.get(checkpoint, :bugfix_attempt),
        bugfix_refix: Map.get(checkpoint, :bugfix_refix)
      })
    )
  end

  # Feature 021, contracts/advanced-record.md §2.3: written in the same
  # transaction as the analyze phase-attempt boundary, so a reader can never
  # see the attempt without the annotation it produced. Absent/nil is a
  # no-op — the feature-run row is left untouched, never cleared back to nil.
  defp write_advanced_with_findings(_feature_key, nil), do: :ok

  defp write_advanced_with_findings(feature_key, record) do
    update_feature_run(feature_key, &%{&1 | advanced_with_findings: record})
  end

  # Feature 072, data-model.md "Attempt outcome": appended in the boundary transaction. A
  # re-written boundary (same `{attempt, refix}`) replaces its entry, never duplicates it.
  defp write_bugfix_outcome(_feature_key, nil), do: :ok

  defp write_bugfix_outcome(feature_key, %{attempt: attempt, refix: refix} = outcome) do
    update_feature_run(feature_key, fn feature ->
      kept =
        for %{attempt: a, refix: r} = o <- feature.bugfix_outcomes || [],
            {a, r} != {attempt, refix},
            do: o

      %{feature | bugfix_outcomes: kept ++ [outcome]}
    end)
  end

  defp write_verify_after_merge(_feature_key, nil), do: :ok

  defp write_verify_after_merge(feature_key, record),
    do: update_feature_run(feature_key, &%{&1 | verify_after_merge: record})

  defp update_feature_run(feature_key, fun) do
    case Mnesia.read(:speckit_feature_run, feature_key, :write) do
      [tuple] ->
        case Records.decode(:speckit_feature_run, tuple) do
          {:ok, feature} ->
            write_masked(Records.encode(fun.(feature)))

          {:error, damaged} ->
            Mnesia.abort(damaged)
        end

      [] ->
        Mnesia.abort({:absent, feature_key})
    end
  end

  defp write_transcript(_attempt_id, nil), do: :ok

  defp write_transcript(attempt_id, body) when is_binary(body) do
    write_masked(
      Records.encode(%Records.Transcript{
        attempt_id: attempt_id,
        body: body,
        bytes: byte_size(body),
        written_at: DateTime.utc_now()
      })
    )
  end

  defp delete_by_index(table, run_key) do
    table
    |> Mnesia.index_read(run_key, :run_key)
    |> Enum.each(&Mnesia.delete(table, elem(&1, 1)))
  end

  defp next_escalation_ordinal(run_key, feature_id) do
    :speckit_escalation
    |> Mnesia.index_read(run_key, :run_key)
    |> Enum.count(fn tuple -> elem(tuple, 3) == feature_id end)
    |> Kernel.+(1)
  end

  defp next_amendment_ordinal(run_key) do
    :speckit_settings_amendment
    |> Mnesia.index_read(run_key, :run_key)
    |> length()
    |> Kernel.+(1)
  end

  # Monotonic per `{run_key, feature_id}` across invocations (resumes):
  # `speckit_clarify_round` rows are never deleted, so counting is enough —
  # same technique as `next_escalation_ordinal/2`.
  defp next_clarify_seq(run_key, feature_id) do
    :speckit_clarify_round
    |> Mnesia.index_read(run_key, :run_key)
    |> Enum.count(fn tuple -> elem(tuple, 3) == feature_id end)
    |> Kernel.+(1)
  end

  # Stored as plain maps (data-model.md), not `NeedsHuman.Question` structs —
  # keeps the store's decode boundary free of a pure-core module dependency
  # and matches `Export.encode/1`'s existing plain-data expectations.
  defp normalize_questions({:numbered, questions}) do
    {:numbered, Enum.map(questions, &Map.from_struct/1)}
  end

  defp normalize_questions({:freeform, text}), do: {:freeform, text}

  # The one edge every record passes through before it is stored (feature 060, FR-012): exact
  # credential values — publishing and registry tokens — become `[masked:NAME]` in every
  # session-text field (transcripts, failure reasons and excerpts, escalations, clarify
  # rounds, checkpoints, park reasons). Ids, atoms and numbers are untouched. With no
  # credential in the environment the record is written as is. Call only from inside a
  # transaction, like `Mnesia.write/1`.
  defp write_masked(record) when is_tuple(record) do
    Mnesia.write(CredentialMask.mask(record, CredentialMask.pairs()))
  end
end
