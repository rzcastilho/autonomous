defmodule Autonomous.Store.Migrations do
  @moduledoc """
  Ordered `{version, description, fun}` list applied at boot inside
  transactions, using `:mnesia.transform_table/3` for attribute changes (018,
  research R13, contracts/schema.md § Schema versioning). Version 1 was the
  schema this feature ships with. Version 2 (feature 019,
  contracts/store-schema-v2.md) is a clean break: no v1 record is readable, so
  its migration **refuses** rather than transforms — a v1 directory aborts
  startup naming the incompatibility (FR-022, FR-023) instead of being
  silently migrated or destroyed.

  Version 3 appends `feature_run.pr_url` — the URL `gh pr create` returned for
  a `:done` feature, which used to be logged and then dropped, leaving the
  console's "View PR" affordance with nothing to link to. A v2 record is
  readable as-is, so this one really does transform: every existing row gets
  `nil` (its PR, if any, was opened before the URL was ever recorded).

  Version 4 (feature 021, contracts/advanced-record.md §2.2) appends
  `feature_run.advanced_with_findings` — the record of a feature that advanced
  under the `:proceed` exhaustion policy past a residual finding the gate
  would otherwise have escalated. Structurally identical to version 3: a plain
  append, every v3 row gets `nil` (the fact did not exist when those rows were
  written).

  Version 5 (feature 022, contracts/store-schema-v5.md) appends
  `feature_run.spec_number` — the repo-monotonic spec number, distinct from
  the wave-local `:number`. A **transform**, not a refusal: every v4 feature
  was built in a directory named for its wave number, so this backfills
  `spec_number` from the row's own `:number` rather than inventing data
  (FR-007).

  Version 6 (feature 029, data-model.md) creates `speckit_clarify_round` — a
  **create**, not a transform: no existing row of any table is touched.
  `Store.Boot` already creates every table `Store.Schema` declares on every
  boot, so this migration only matters for a node whose on-disk schema
  predates the table.

  Version 7 (feature 035, contracts/store-schema-v7.md) appends
  `speckit_run.continue_restore_failure` — the durable note left when a
  refused `continue_run/1` could not re-park the run. A plain **transform**:
  every v6 row gets `nil` (the fact did not exist when it was written).

  Version 9 (feature 047, data-model.md) appends `speckit_feature_run.attachments`
  — the manifest of files a single-spec run was started with. A plain
  **transform**: every v8 row gets `nil` ("written before 047"), distinct from
  `[]` ("no attachments"). Migration 5 now pins its own attribute list instead
  of reading the current schema, which a v9 table would have made one longer
  than the tuple v5 builds.

  Version 10 (feature 051, contracts/store-schema-v10.md) appends
  `speckit_feature_run.issue` — the link (`number`, `url`, `title`,
  `default_branch`) of the GitHub issue a single-spec run was started from. A
  plain **transform**: every v9 row gets `nil` ("no issue"; the spec needs no
  distinction between "before 051" and "not started from an issue").

  Version 11 (feature 059, contracts/store-schema-v11.md) appends
  `speckit_run_settings.sources` — where each recorded run setting came from
  (`run_option | recorded | file | default`). A plain **transform**: every v10 row
  gets `nil`, which reads as `recorded` (the value was captured before sources existed).

  Version 12 (feature 066, data-model.md) appends `speckit_phase_attempt.harness` — the name of
  the harness the attempt's session ran on. A plain **transform**: every v11 row gets `nil`,
  which reads as the default harness (`claude`, the only one that existed) through
  `Records.PhaseAttempt.harness/1`.

  Version 13 (feature 070, data-model.md) appends `speckit_feature_run.workflow` and
  `bugfix_attempt` to both `speckit_phase_attempt` and `speckit_checkpoint`. A plain
  **transform**: every v12 row gets `nil`, which reads as the spec-driven workflow with no
  bugfix attempt.

  Version 14 (feature 072, data-model.md) appends `speckit_feature_run.bugfix_outcomes` and
  `verify_after_merge`, and `speckit_checkpoint.bugfix_refix`. A plain **transform**: every v13 row
  gets `nil`, which reads as no recorded outcome, no verify-after-merge annotation and no re-fix
  in progress.

  Version 8 (feature 040, data-model.md) appends
  `speckit_phase_attempt.conversations` — the list of conversation refs, one per
  session the attempt drove. A plain **transform**: every v7 row gets `nil`,
  which means "written before 040, no conversation recorded" and stays distinct
  from `[]` ("recorded, no session"). No row is dropped or rewritten lossily.
  """

  alias Autonomous.Store.Mnesia

  @type migration :: {pos_integer(), String.t(), (-> :ok | {:error, term()})}

  # The exact attribute shape each historical migration transforms INTO — not
  # `Schema.table/1`, which always reflects the CURRENT (latest) schema and
  # would hand a later version's attribute count to an earlier version's
  # transform.
  @feature_run_v3_attributes [
    :key,
    :run_key,
    :feature_id,
    :slug,
    :path,
    :number,
    :group,
    :created_at,
    :status,
    :terminal_reason,
    :worktree_path,
    :branch,
    :pr_description,
    :started_at,
    :ended_at,
    :pr_url
  ]

  @feature_run_v4_attributes [
    :key,
    :run_key,
    :feature_id,
    :slug,
    :path,
    :number,
    :group,
    :created_at,
    :status,
    :terminal_reason,
    :worktree_path,
    :branch,
    :pr_description,
    :started_at,
    :ended_at,
    :pr_url,
    :advanced_with_findings
  ]

  @run_v7_attributes [
    :key,
    :repo_id,
    :run_id,
    :state,
    :outcome,
    :outcome_index,
    :started_at,
    :ended_at,
    :duration_ms,
    :spend_usd,
    :record_complete?,
    :halt_reason,
    :stopped_by,
    :stopped_reason,
    :scope,
    :layout,
    :superseded_by,
    :schema_version,
    :continue_restore_failure
  ]

  @phase_attempt_v8_attributes [
    :attempt_id,
    :run_key,
    :feature_key,
    :phase,
    :ordinal,
    :step,
    :label,
    :started_at,
    :ended_at,
    :duration_ms,
    :outcome,
    :model,
    :cost_usd,
    :cost_kind,
    :substep,
    :session_id,
    :error,
    :conversations
  ]

  # v12 transforms INTO the v8 shape plus :harness; migration 12 is given the v8 list as input.
  @phase_attempt_v12_attributes @phase_attempt_v8_attributes ++ [:harness]

  # v5 shape: v4 plus the appended :spec_number (what migration 5 transforms INTO).
  @feature_run_v5_attributes @feature_run_v4_attributes ++ [:spec_number]

  @feature_run_v9_attributes @feature_run_v5_attributes ++ [:attachments]

  @feature_run_v10_attributes @feature_run_v9_attributes ++ [:issue]

  # v13 shapes (what migration 13 transforms INTO).
  @feature_run_v13_attributes @feature_run_v10_attributes ++ [:workflow]

  @phase_attempt_v13_attributes @phase_attempt_v12_attributes ++ [:bugfix_attempt]

  @checkpoint_v13_attributes [
    :key,
    :run_key,
    :phase,
    :last_completed_phase,
    :status,
    :reason,
    :session_id,
    :implement_chunk,
    :analyze_remediation,
    :updated_at,
    :bugfix_attempt
  ]

  # v14 shapes (what migration 14 transforms INTO).
  @feature_run_v14_attributes @feature_run_v13_attributes ++
                                [:bugfix_outcomes, :verify_after_merge]

  @checkpoint_v14_attributes @checkpoint_v13_attributes ++ [:bugfix_refix]

  # v11 shape of speckit_run_settings (what migration 11 transforms INTO).
  @run_settings_v11_attributes [:run_key, :settings, :captured_at, :sources]

  # Position of :number in a v4 tuple: +1 for the record tag at element 0.
  @number_index Enum.find_index(@feature_run_v4_attributes, &(&1 == :number)) + 1

  @doc "The schema version this build of the orchestrator understands."
  @spec current_version() :: pos_integer()
  def current_version, do: 14

  @doc "Every migration, ascending by version."
  @spec all() :: [migration()]
  def all do
    [
      {2, "019 clean break — pre-019 records are not readable",
       fn -> {:error, {:incompatible_record, 1}} end},
      {3, "append feature_run.pr_url", &add_pr_url/0},
      {4, "append feature_run.advanced_with_findings", &add_advanced_with_findings/0},
      {5, "append feature_run.spec_number (backfilled from :number)", &add_spec_number/0},
      {6, "create speckit_clarify_round", &create_clarify_round/0},
      {7, "append speckit_run.continue_restore_failure", &add_continue_restore_failure/0},
      {8, "append speckit_phase_attempt.conversations", &add_conversations/0},
      {9, "append speckit_feature_run.attachments", &add_attachments/0},
      {10, "append speckit_feature_run.issue", &add_issue/0},
      {11, "append speckit_run_settings.sources", &add_run_settings_sources/0},
      {12, "append speckit_phase_attempt.harness", &add_attempt_harness/0},
      {13, "append feature workflow and bugfix attempt", &add_bugfix_fields/0},
      {14, "append bugfix outcomes, verify-after-merge and re-fix count",
       &add_bugfix_routing_fields/0}
    ]
  end

  # `:pr_url` is the last attribute in the v3 table shape, so the transform is
  # a plain append — no field of an existing row moves position.
  defp add_pr_url do
    transform_table(
      :speckit_feature_run,
      &Tuple.insert_at(&1, tuple_size(&1), nil),
      @feature_run_v3_attributes
    )
  end

  # `:advanced_with_findings` is the last attribute in the v4 table shape, so
  # this is likewise a plain append.
  defp add_advanced_with_findings do
    transform_table(
      :speckit_feature_run,
      &Tuple.insert_at(&1, tuple_size(&1), nil),
      @feature_run_v4_attributes
    )
  end

  # `:spec_number` is the last attribute in the current table shape.
  # Backfilled from the row's own `:number` (FR-007), not `nil` — a plain
  # append with a derived value, not an invented one.
  defp add_spec_number do
    transform_table(
      :speckit_feature_run,
      &Tuple.insert_at(&1, tuple_size(&1), elem(&1, @number_index)),
      @feature_run_v5_attributes
    )
  end

  # `:continue_restore_failure` is the last attribute in the v7 table shape,
  # so this is a plain append.
  defp add_continue_restore_failure do
    transform_table(
      :speckit_run,
      &Tuple.insert_at(&1, tuple_size(&1), nil),
      @run_v7_attributes
    )
  end

  # `:conversations` is the last attribute in the v8 table shape: a plain append.
  defp add_conversations do
    transform_table(
      :speckit_phase_attempt,
      &Tuple.insert_at(&1, tuple_size(&1), nil),
      @phase_attempt_v8_attributes
    )
  end

  # `:attachments` is the last attribute in the v9 table shape: a plain append.
  # `nil` = "written before 047"; distinct from `[]` ("no attachments").
  defp add_attachments do
    transform_table(
      :speckit_feature_run,
      &Tuple.insert_at(&1, tuple_size(&1), nil),
      @feature_run_v9_attributes
    )
  end

  # `:issue` is the last attribute in the v10 table shape: a plain append.
  # `nil` = no issue (pre-051 rows and runs not started from an issue alike).
  defp add_issue do
    transform_table(
      :speckit_feature_run,
      &Tuple.insert_at(&1, tuple_size(&1), nil),
      @feature_run_v10_attributes
    )
  end

  # `:sources` is the last attribute in the v11 table shape: a plain append.
  # `nil` = "captured before 059", rendered as `recorded` for every key.
  defp add_run_settings_sources do
    transform_table(
      :speckit_run_settings,
      &Tuple.insert_at(&1, tuple_size(&1), nil),
      @run_settings_v11_attributes
    )
  end

  # `:harness` is the last attribute in the v12 table shape: a plain append.
  # `nil` = "written before 066", read as the default harness.
  defp add_attempt_harness do
    transform_table(
      :speckit_phase_attempt,
      &Tuple.insert_at(&1, tuple_size(&1), nil),
      @phase_attempt_v12_attributes
    )
  end

  # One appended attribute per table, all `nil`: `workflow` reads as `:sdd`.
  defp add_bugfix_fields do
    append = &Tuple.insert_at(&1, tuple_size(&1), nil)

    with :ok <- transform_table(:speckit_feature_run, append, @feature_run_v13_attributes),
         :ok <- transform_table(:speckit_phase_attempt, append, @phase_attempt_v13_attributes) do
      transform_table(:speckit_checkpoint, append, @checkpoint_v13_attributes)
    end
  end

  # Feature 072: two appended attributes on the feature run, one on the checkpoint, all `nil`.
  defp add_bugfix_routing_fields do
    with :ok <-
           transform_table(
             :speckit_feature_run,
             fn tuple ->
               tuple
               |> Tuple.insert_at(tuple_size(tuple), nil)
               |> then(&Tuple.insert_at(&1, tuple_size(&1), nil))
             end,
             @feature_run_v14_attributes
           ) do
      transform_table(
        :speckit_checkpoint,
        &Tuple.insert_at(&1, tuple_size(&1), nil),
        @checkpoint_v14_attributes
      )
    end
  end

  defp create_clarify_round, do: Mnesia.create_table(:speckit_clarify_round)

  @doc """
  Apply every migration whose version is greater than `from_version`
  (`nil` means "apply everything", i.e. a fresh schema with no prior
  version recorded), in ascending order. `:ok` once every pending migration
  has run; `{:error, reason}` on the first failure, leaving later migrations
  unapplied.
  """
  @spec apply_pending(pos_integer() | nil) :: :ok | {:error, term()}
  def apply_pending(from_version) do
    floor = from_version || 0

    all()
    |> Enum.filter(fn {version, _description, _fun} -> version > floor end)
    |> Enum.sort_by(fn {version, _description, _fun} -> version end)
    |> Enum.reduce_while(:ok, fn {_version, _description, fun}, :ok ->
      case fun.() do
        :ok -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  @doc """
  Helper a migration's `fun` calls to change a table's attribute shape.

  A no-op when the table already has `new_attributes` (or a later shape that extends
  them). Mnesia commits each transform on its own, durably, while the schema version is
  a separate write made after the last one: a node that dies in between restarts with
  migrated tables under the old version, and running the transform again would append
  the attribute twice and abort every later boot with "Bad arity".
  """
  @spec transform_table(atom(), (tuple() -> tuple()), [atom()]) :: :ok | {:error, term()}
  def transform_table(table, fun, new_attributes) do
    if List.starts_with?(Mnesia.table_info(table, :attributes), new_attributes),
      do: :ok,
      else: Mnesia.transform_table(table, fun, new_attributes)
  end
end
