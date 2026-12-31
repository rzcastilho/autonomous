defmodule Autonomous.Telemetry do
  @moduledoc """
  Telemetry event names and an optional default logging handler.

  Events (emitted by `FeatureRunner`):

    * `[:speckit, :phase, :start]` — measurements `%{system_time}`, metadata
      `%{feature_id, phase, model, step}`.
    * `[:speckit, :phase, :stop]` — measurements `%{duration}`, metadata adds
      `%{outcome, cost}`.
    * `[:speckit, :phase, :exception]` — measurements `%{duration}`, metadata
      adds `%{kind, reason}`. (Emitted via `:telemetry.span/3`.)
    * `[:speckit, :feature, :terminal]` — measurements `%{cost_total,
      system_time}`, metadata `%{feature_id, status, reason}`.
    * `[:speckit, :feature, :drained]` — measurements `%{system_time}`,
      metadata `%{feature_id}`. Fires instead of `[:speckit, :feature,
      :terminal]` when a supersession drain (026) stops the worker at a
      boundary — the feature row stays `:running` for supersession to mark
      `:ended_by_supersession`, so this is deliberately distinct from a
      terminal status (FR-011).

  Events (emitted by `Autonomous.Workers` — 026,
  `contracts/workers.md`):

    * `[:speckit, :drain, :start]` — measurements `%{}`, metadata `%{repo_id,
      feature_ids}`. Fires when `drain/1` begins waiting for a non-empty
      registry (never for an empty one — FR-012).
    * `[:speckit, :drain, :stop]` — measurements `%{}`, metadata `%{repo_id,
      feature_ids, result: :ok | :timeout}`.

  Events (emitted by `ChunkRunner`, one `:implement` step's chunk loop —
  `specs/015-implement-phase-chunking/contracts/telemetry-chunk.md` §1):

    * `[:speckit, :chunk, :start]` / `:stop` / `:exception` — the
      `[:speckit, :chunk]` `:telemetry.span/3` around one chunk session,
      metadata `%{feature_id, phase: :implement, scope, ordinal, total,
      number, title, attempt, sessions_used, ceiling, model}` (`:stop` adds
      `%{outcome, cost, completed_before, completed_after}`; `:exception`
      adds `%{kind, reason}`).
    * `[:speckit, :chunk, :resolved]` — measurements `%{}`, metadata
      `%{feature_id, match_kind, ordinal, number, title, requested}`.

  Events (emitted by `AnalyzeRunner`, one `:analyze` step's auto-remediation
  loop — `specs/017-analyze-auto-remediation/contracts/telemetry-console.md` §1):

    * `[:speckit, :remediation, :start]` / `:stop` / `:exception` — the
      `[:speckit, :remediation]` `:telemetry.span/3` around one corrective
      attempt, metadata `%{feature_id, phase: :analyze, attempt, limit,
      threshold, findings_count, max_severity, model}` (`:stop` adds
      `%{outcome, cost}`; `:exception` adds `%{kind, reason}`).

    The `[:speckit, :phase]` span for `phase: :analyze` additionally carries
    `attempt` / `limit` **only while the loop is enabled**; with the loop off
    the metadata map is byte-identical to pre-017 (FR-010, SC-007a).

  Events (run-level, no `feature_id`; emitted by `Coordinator.init/1`):

    * `[:speckit, :run, :start]` — measurements `%{system_time}`, metadata
      `%{run_key}` (`nil` for a store-less Coordinator). Fires once per
      Coordinator start, including a crash-recovery restart of the same run.
      Feature ids are per-wave, so `ConsoleProjection` drops its per-feature
      slices when `run_key` changes — otherwise wave B's `002` inherits
      wave A's `002` phase timeline.

  Events (run-level, no `feature_id`; `specs/016-resume-backlog-scope/contracts/manifest-guard.md`):

    * `[:speckit, :run, :scope_narrowing_refused]` — measurements
      `%{dropped_count}`, metadata `%{segment, recorded, attempted, dropped}`.
      Fires when a write would drop a currently-recorded feature id; the
      write is refused and the existing record is left untouched. Pre-018 —
      the store's write path structurally cannot narrow a run's feature set
      (018), so this event no longer fires; the handler remains harmless.

  Events (emitted by `Store.Writer` — 018, persistence-failure.md): a write
  failure is recorded in `Store.Health` and, so it is observable outside the
  persistence flag too, emitted here:

    * `[:speckit, :store, :write_failed]` — measurements `%{}`, metadata
      `%{reason}`. Fires on any aborted `Store.Writer` transaction, driving
      `FeatureRunner`'s drain check and `Coordinator`'s release check.

  Event (emitted by `Store.LossMonitor`):

    * `[:speckit, :store, :writes_dropped]` — measurements `%{}`, metadata
      `%{detail}`. Fires when `:mnesia` discarded a transaction log it could
      not read: memory still holds those writes, disk does not. Reported
      only; it never stops a run.

  Events (emitted by `Autonomous` — 018 Phase 6,
  contracts/capacity-and-prune.md):

    * `[:speckit, :store, :capacity_refused]` — measurements
      `%{shortfall_bytes, reclaimable_bytes}`, metadata `%{repo}`. Fires when
      `run/1`'s capacity preflight refuses (FR-031b).
    * `[:speckit, :store, :pruned]` — measurements `%{bytes_reclaimed}`,
      metadata `%{repo_id, removed}`. Fires after `prune/1` executes
      (FR-031a) — the only mechanism that removes recorded state.

  Events (emitted by `Autonomous` — 019, FR-018; chain-stop
  semantics 027 US1): neither publish outcome is merely swallowed. An
  ad-hoc feature's publish failure never fails the run (FR-007) — its local
  branch is never part of the chain either way. A **backlog** feature's
  publish failure converts its terminal from `:done` to `:failed`
  (`{:publish_failed, kind, detail}`) and stops the chain; its branch never
  becomes the next feature's base:

    * `[:speckit, :publish, :opened]` — measurements `%{}`, metadata
      `%{feature_id, url}`. Fires when `publish_feature/3` (push + PR open)
      succeeds; `url` is what `gh pr create` returned, and is also persisted
      (`Store.Writer.record_pr_url/3`) so it survives a restart.
    * `[:speckit, :publish, :failed]` — measurements `%{}`, metadata
      `%{feature_id, kind, reason}`. Fires when `publish_feature/3` fails.
      `kind` is the normalized reason's `:empty_branch | :push_failed |
      :pr_failed` tag.

    * `[:speckit, :bugfix, :outcome]` — (072) measurements `%{}`, metadata
      `%{feature_id, outcome}`: a bug fix's attempt ended (or a re-fix started); `outcome` is the
      entry written to the run record (`attempt`, `refix`, `route`, `cause`, `at`).

  Call `attach_default_logger/0` from `iex` to log every event.
  """

  require Logger

  alias Autonomous.PublishOutcome

  @phase [:speckit, :phase]
  @chunk [:speckit, :chunk]
  @remediation [:speckit, :remediation]
  @events [
    [:speckit, :phase, :start],
    [:speckit, :phase, :stop],
    [:speckit, :phase, :exception],
    [:speckit, :feature, :terminal],
    [:speckit, :feature, :drained],
    [:speckit, :drain, :start],
    [:speckit, :drain, :stop],
    [:speckit, :chunk, :start],
    [:speckit, :chunk, :stop],
    [:speckit, :chunk, :exception],
    [:speckit, :chunk, :resolved],
    [:speckit, :remediation, :start],
    [:speckit, :remediation, :stop],
    [:speckit, :remediation, :exception],
    [:speckit, :run, :start],
    [:speckit, :run, :scope_narrowing_refused],
    [:speckit, :store, :write_failed],
    [:speckit, :store, :writes_dropped],
    [:speckit, :store, :capacity_refused],
    [:speckit, :store, :pruned],
    [:speckit, :bugfix, :outcome],
    [:speckit, :publish, :opened],
    [:speckit, :publish, :failed],
    [:speckit, :engine, :cleanup]
  ]

  @doc "The `:telemetry.span/3` prefix for phase events."
  @spec phase_span() :: [atom()]
  def phase_span, do: @phase

  @doc "The `:telemetry.span/3` prefix for chunk events."
  @spec chunk_span() :: [atom()]
  def chunk_span, do: @chunk

  @doc "The `:telemetry.span/3` prefix for auto-remediation attempt events."
  @spec remediation_span() :: [atom()]
  def remediation_span, do: @remediation

  @doc "All emitted event names."
  @spec events() :: [[atom()]]
  def events, do: @events

  @doc "Attach a handler that logs every orchestrator event. Idempotent-ish."
  @spec attach_default_logger() :: :ok | {:error, :already_exists}
  def attach_default_logger do
    :telemetry.attach_many("speckit-default-logger", @events, &__MODULE__.handle_event/4, nil)
  end

  @doc false
  def handle_event([:speckit, :phase, :stop], %{duration: dur}, meta, _cfg) do
    Logger.info(
      "phase #{meta.phase} feature=#{meta.feature_id} outcome=#{inspect(meta[:outcome])} " <>
        "cost=#{inspect(meta[:cost])} #{ms(dur)}ms model=#{meta.model}"
    )
  end

  def handle_event([:speckit, :feature, :terminal], meas, meta, _cfg) do
    Logger.info(
      "feature #{meta.feature_id} terminal=#{meta.status} reason=#{inspect(meta.reason)} " <>
        "cost_total=#{inspect(meas.cost_total)}"
    )
  end

  def handle_event([:speckit, :feature, :drained], _meas, meta, _cfg) do
    Logger.info("feature #{meta.feature_id} drained (superseded)")
  end

  def handle_event([:speckit, :drain, :start], _meas, meta, _cfg) do
    Logger.info(
      "drain start: repo=#{inspect(meta.repo_id)} feature_ids=#{inspect(meta.feature_ids)}"
    )
  end

  def handle_event([:speckit, :drain, :stop], _meas, meta, _cfg) do
    Logger.info(
      "drain stop: repo=#{inspect(meta.repo_id)} feature_ids=#{inspect(meta.feature_ids)} " <>
        "result=#{meta.result}"
    )
  end

  def handle_event([:speckit, :remediation, :stop], %{duration: dur}, meta, _cfg) do
    Logger.info(
      "auto-remediation attempt #{meta.attempt}/#{meta.limit} feature=#{meta.feature_id} " <>
        "outcome=#{inspect(meta[:outcome])} cost=#{inspect(meta[:cost])} #{ms(dur)}ms " <>
        "findings=#{meta.findings_count} threshold=#{meta.threshold}"
    )
  end

  def handle_event([:speckit, :run, :scope_narrowing_refused], _meas, meta, _cfg) do
    Logger.warning(
      "run scope narrowing refused: dropped=#{inspect(meta.dropped)} " <>
        "recorded=#{inspect(meta.recorded)} segment=#{inspect(meta.segment)}"
    )
  end

  def handle_event([:speckit, :store, :writes_dropped], _meas, meta, _cfg) do
    Logger.error(
      "store dropped committed writes before they reached disk; memory still has them, " <>
        "a restart will lose them: #{meta.detail}"
    )
  end

  def handle_event([:speckit, :store, :write_failed], _meas, meta, _cfg) do
    Logger.error("store write failed: reason=#{inspect(meta.reason)}")
  end

  def handle_event([:speckit, :store, :capacity_refused], meas, meta, _cfg) do
    Logger.warning(
      "store capacity refused run: repo=#{inspect(meta.repo)} " <>
        "shortfall_bytes=#{meas.shortfall_bytes} reclaimable_bytes=#{meas.reclaimable_bytes}"
    )
  end

  def handle_event([:speckit, :store, :pruned], meas, meta, _cfg) do
    Logger.info(
      "store pruned: repo_id=#{meta.repo_id} removed=#{inspect(meta.removed)} " <>
        "bytes_reclaimed=#{meas.bytes_reclaimed}"
    )
  end

  def handle_event([:speckit, :publish, :opened], _meas, meta, _cfg) do
    Logger.info("feature #{meta.feature_id} PR opened: #{meta.url}")
  end

  def handle_event([:speckit, :publish, :failed], _meas, meta, _cfg) do
    Logger.warning(
      "feature #{meta.feature_id} PR publish failed: " <>
        (PublishOutcome.describe(meta.reason) || inspect(meta.reason))
    )
  end

  def handle_event([:speckit, :engine, :cleanup], %{duration: dur}, meta, _cfg) do
    Logger.debug(
      "engine cleanup feature=#{meta.feature_id} phase=#{meta.phase} result=#{meta.result} " <>
        "residue=#{inspect(meta.residue)} #{ms(dur)}ms"
    )
  end

  def handle_event(_event, _meas, _meta, _cfg), do: :ok

  defp ms(native), do: System.convert_time_unit(native, :native, :millisecond)
end
