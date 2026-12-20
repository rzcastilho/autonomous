defmodule Autonomous do
  @moduledoc """
  Operator facade for the orchestrator.

  `run/1` loads the backlog, starts a per-run `Coordinator`, and releases the
  first feature; features then run to terminal states one at a time, in
  ascending numeric order, each stacked on the previous feature's branch (019).
  `status/0` reports the live run. The operator surface is the `iex` prompt
  inside the container (`scripts/autonomous shell`) plus the LiveView console
  served by the same instance (`Autonomous.Web`).
  """

  alias Autonomous.{
    BugDir,
    Bugfix,
    BugfixNote,
    BugReport,
    Attachments,
    Backlog,
    Config,
    ContainerGuard,
    Coordinator,
    DeclaredEnvironment,
    EnvironmentChange,
    Feature,
    FeatureRunner,
    HarnessReadiness,
    HarnessRoute,
    InteractiveClarify,
    Instance,
    Issue,
    IssueGuard,
    IssueReader,
    IssueRef,
    Layout,
    Ledger,
    Pipeline,
    PrText,
    PublishAuth,
    PublishOutcome,
    PullRequest,
    Recovery,
    Release,
    Remediation,
    Report,
    RepoIdentity,
    RunContext,
    RunDefaults,
    RuntimeNotice,
    SettingSource,
    SingleSpec,
    SpecNumber,
    StackTracker,
    Store,
    TargetPreflight,
    Worktree,
    Workers
  }

  alias Autonomous.Store.{Capacity, Export, Ids, Migrations, Prune, Query, Writer}
  alias Autonomous.InteractiveClarify.AnswerSet
  alias Autonomous.NeedsHuman

  require Logger

  @coordinator Autonomous.Coordinator
  @stack_tracker Autonomous.StackTracker

  @doc """
  Start a run. Options (all optional):

    * `:features` — explicit backlog; defaults to `Backlog.load!/1` over the
      configured repo + breakdown dir.
    * `:slug` (alias `:package`) — the breakdown package under
      `specs/autonomous/breakdown/<slug>/` to run. Defaults to the only package
      present; two or more with none named is refused with
      `{:error, {:ambiguous_breakdown_package, slugs}}` (unless `:features` is
      given, which reads no package from disk).
    * `:owner` — pid to receive `{:run_complete, report}` (defaults to caller).
    * `:runner` — override the feature runner (tests inject a fake); defaults to
      spawning `FeatureRunner` in a fresh worktree under `RunnerSup`.
    * `:executor` — `(feature, base, notify)` seam for the stacked runner
      (tests inject a fake); defaults to spawning `FeatureRunner` in a fresh
      worktree branched from `base`.
    * `:publisher` — override the PR opener (tests inject a fake);
      `(repo, spec) -> {:ok, url} | {:error, term}`.
    * `:run_key` — a resume path (016/018) that already resolved the store's
      `{repo_id, run_id}` to continue (`resume/2`, `resume_run/1`) supplies
      it here, skipping `Store.Writer.open_run/2` entirely so the resumed
      run writes into its existing record instead of superseding it. Absent
      (default) — a fresh run stops any prior Coordinator, drains every
      worker still registered for the repo (026, bounded by each worker's
      own session deadline — `{:error, {:drain_timeout, stuck}}` supersedes
      nothing and starts nothing), then opens (and, per FR-034, supersedes
      any prior in-flight run for the repo).

  019: every run is a stacked sequential run — one feature at a time, in
  ascending numeric order, each branching from the previous completed
  feature's branch and publishing a PR against it. There is no run-mode or
  concurrency opt anymore: `:pr_workflow` and `:max_concurrency` are retired
  and refused (`{:error, {:preflight, [{:retired_option, key}]}}`), before any other
  preflight step and before any side effect (FR-004, SC-005,
  contracts/run-start.md).

  Captures the run-shaping settings (`plan_stack`, `pr_base`, `pr_remote`,
  the five `auto_remediation*` keys, the interactive-clarify keys) from the
  effective opts at call time (`RunContext.capture/1`) and threads them into
  every feature's `FeatureRunner.run/2` call, so a diverted feature's
  checkpoint records the run shape it actually ran under (FR-006) — see
  `specs/007-resume-self-sufficient/contracts/run_context.md`.

  Preflights repository identity (`RepoIdentity.resolve/1`) and the run
  directory `Layout` (FR-011) before releasing any work: a repo with no
  `origin` remote is refused with `{:error, {:preflight, [{:no_origin, repo}]}}`
  and starts no work (FR-002, SC-004). `run_spec/2` inherits this same
  preflight, since it delegates to `run/1` once its single-feature seed is
  prepared.

  Also preflights the analyze auto-remediation settings (017, FR-011; 021,
  FR-010): an out-of-range `:auto_remediation_attempt_limit`, an unrecognized
  `:auto_remediation_threshold`, an unknown `:auto_remediation_model`, or an
  unrecognized `:auto_remediation_exhaustion_policy` (any value other than
  `:escalate`/`:proceed` or the matching string) refuses the run with e.g.
  `{:error, {:preflight, [{:invalid_attempt_limit, 0}]}}` and starts no
  work — no clamping, no silent default.

  Also preflights the store (018, FR-009/FR-031b): unwritable at start, or
  under its capacity ceiling with no reclaimable headroom, both refuse with
  `{:error, {:preflight, [...]}}` before a single phase runs and before the
  prior in-flight run (if any) is superseded. The target + `:pr_remote`
  preflight (`TargetPreflight.verify/2`) is unconditional (FR-003) — skipped only
  when a `:runner`/`:executor` seam is injected (test mode).

  019: a `:parked` run for the repository refuses with `{:error,
  {:parked_run, run_id, [:continue, :end]}}` (FR-020a) — preflight step 3,
  before layout resolution and before the store writability/capacity checks
  (contracts/run-start.md § Preflight order). Resolve it first via
  `continue_run/1` or `end_run/1` (`resolve/2` dispatches both from an
  operator's `:decision`).

  Returns `{:ok, coordinator_pid}`, or `{:error, {:preflight, problems}}` if
  any preflight step fails.
  """
  @spec run(keyword()) :: GenServer.on_start() | {:error, term()}
  def run(opts \\ []) do
    # Retired-option refusal is the FIRST preflight step (contracts/run-start.md
    # § Preflight order) — before remediation settings, before the store run
    # opens, before a run directory is ensured. A refused start supersedes
    # nothing and creates nothing. 039: it also precedes capturing the run
    # context, so a retired option's value is never even read.
    with :ok <- reject_retired_opts(opts),
         :ok <- reject_attachments_opt(opts),
         :ok <- reject_issue_opt(opts),
         :ok <- reject_workflow_opt(opts),
         {:ok, opts} <- normalize_harness_opt(opts),
         run_context = RunContext.capture(opts),
         {:ok, _settings} <- preflight_remediation(run_context),
         {:ok, _settings} <- preflight_interactive_clarify(run_context),
         :ok <- preflight_bugfix_limit(run_context),
         :ok <- preflight_parked_run(opts),
         {:ok, layout} <- preflight_layout(opts),
         run_context = record_bugfix_limit(run_context, opts),
         {:ok, run_key} <- open_or_continue_run(opts, run_context, layout) do
      opts = Keyword.put(opts, :features, resolve_features(opts, layout))
      run_stacked(opts, run_context, layout, run_key)
    end
  end

  # 019, FR-020a/FR-020b: a `:parked` run for the repository blocks every new
  # backlog/ad-hoc start until the operator resolves it — checked directly
  # (not left to `Store.Writer.open_run/2`'s own transactional guard, T010)
  # so the refusal lands as preflight step 3, before layout resolution and
  # any directory/store side effect, per contracts/run-start.md. When
  # `continue_run/1` itself calls `run/1` (via `resume/2`) the run it is
  # continuing is still `:parked` (035 flips it last), so it is not counted.
  defp preflight_parked_run(opts) do
    repo_id = RepoIdentity.partition(Config.repo())

    continuing =
      with {:ok, %{run_key: run_key}} <- Keyword.fetch(opts, :continue_parked), do: run_key

    case Store.parked_run(repo_id) do
      :none -> :ok
      {:ok, %{run_id: run_id}} when continuing == {repo_id, run_id} -> :ok
      {:ok, %{run_id: run_id}} -> {:error, {:parked_run, run_id, [:continue, :end]}}
      {:error, reason} -> {:error, {:preflight, [{:store_read_failed, reason}]}}
    end
  end

  # 019, FR-004/SC-005: `:pr_workflow`/`:max_concurrency` are retired — they
  # named a run-shape decision that no longer exists — refused by name, not
  # silently ignored, on every entry point that ultimately starts or
  # continues a run. 039: `:budget_usd` (cost is informational — runs never
  # stop on spend) and `:containment_profile` (one containment behaviour)
  # join them, refused the same way.
  @retired_opts [:pr_workflow, :max_concurrency, :budget_usd, :containment_profile]

  defp reject_retired_opts(opts) do
    case Enum.filter(@retired_opts, &Keyword.has_key?(opts, &1)) do
      [] -> :ok
      retired -> {:error, {:preflight, Enum.map(retired, &{:retired_option, &1})}}
    end
  end

  # 066: the `harness:` run option (`default` and per-key routes) is validated against the
  # catalog before anything is created and becomes the two `RunContext` opts
  # (`:harness_default`, `:harness_routes`), which carry the same precedence as every other
  # captured setting (run option > recorded > file > built-in default). Idempotent: once
  # normalized there is no `:harness` key left.
  defp normalize_harness_opt(opts) do
    case Keyword.pop(opts, :harness) do
      {nil, opts} ->
        {:ok, opts}

      {value, opts} ->
        case HarnessRoute.parse_option(value) do
          {:ok, %{default: default, routes: routes}} ->
            opts = if default, do: Keyword.put(opts, :harness_default, default), else: opts
            opts = if routes == %{}, do: opts, else: Keyword.put(opts, :harness_routes, routes)
            {:ok, opts}

          {:error, violations} ->
            {:error, {:run_harness_invalid, violations}}
        end
    end
  end

  # 047: attachments are supplied once, to `run_spec/2`, and then live in the run
  # record. `run/1` (and so `resume/2`/`continue_run/1`, which route through it)
  # never accepts them — they are restored from the record, not re-supplied.
  defp reject_attachments_opt(opts) do
    if Keyword.has_key?(opts, :attachments),
      do: {:error, {:unsupported_option, :attachments}},
      else: :ok
  end

  # 051: the issue link is supplied once, to `run_spec/2`, and then lives in the
  # run record. `run/1`, `resume/2`, `continue_run/1` and `resume_run/1` never
  # accept it — they use the stored link.
  defp reject_issue_opt(opts) do
    if Keyword.has_key?(opts, :issue),
      do: {:error, {:unsupported_option, :issue}},
      else: :ok
  end

  # 070: the workflow is chosen once, by `run_spec/2`, and then lives on the feature record.
  defp reject_workflow_opt(opts) do
    if Keyword.has_key?(opts, :workflow),
      do: {:error, {:unsupported_option, :workflow}},
      else: :ok
  end

  # `:sdd` and `:bugfix`, as atoms or the strings a console or config hands over.
  defp pop_workflow(opts) do
    {value, opts} = Keyword.pop(opts, :workflow, :sdd)

    case value do
      v when v in [:sdd, "sdd", nil] -> {:ok, :sdd, opts}
      v when v in [:bugfix, "bugfix"] -> {:ok, :bugfix, opts}
      other -> {:error, {:invalid_workflow, other}}
    end
  end

  # 018: a resume path already resolved the run to continue (`:run_key`) —
  # writing into the existing record, never superseding it. A fresh run
  # opens a new one, which *does* supersede any prior in-flight run for this
  # repo (FR-023/FR-034) — preflighted for writability and capacity first
  # (FR-009/FR-031b), so a refusal supersedes nothing.
  #
  # 026 (contracts/facade-supersession.md): once those preflights pass, the
  # prior Coordinator is stopped (moved here from `start_run/2`, whose own
  # call is now a no-op) and every worker still registered for this
  # repository is drained — bounded by each worker's own session deadline,
  # no wait at all when none is registered (FR-012/SC-005) — *before*
  # `Store.open_run/2` supersedes the prior record. A drain timeout returns
  # `{:error, {:drain_timeout, stuck}}` here, superseding nothing and
  # starting no Coordinator (FR-004, SC-006).
  defp open_or_continue_run(opts, run_context, layout) do
    case Keyword.fetch(opts, :run_key) do
      {:ok, run_key} ->
        {:ok, run_key}

      :error ->
        with :ok <- preflight_store_writable(),
             :ok <- preflight_store_capacity() do
          repo_id = RepoIdentity.partition(Config.repo())
          features = resolve_features(opts, layout)

          stop_previous_run()

          with :ok <- Workers.drain(repo_id) do
            open_store_run(repo_id, features, run_context, layout, opts)
          end
        end
    end
  end

  defp open_store_run(repo_id, features, run_context, layout, opts) do
    case Store.open_run(repo_id, %{
           features: store_features(features),
           settings: RunContext.to_map(run_context),
           sources: run_sources(opts),
           scope: layout_scope(layout),
           layout: layout
         }) do
      {:ok, run_id} -> {:ok, {repo_id, run_id}}
      {:error, reason} -> {:error, {:preflight, [{:store_open_failed, reason}]}}
    end
  end

  # 070: a bug fix run on the default limit still names where the limit came from.
  defp run_sources(opts) do
    sources = SettingSource.capture_sources(opts, RunDefaults.current(), [])

    if features_workflow(opts) == :bugfix,
      do:
        Enum.reduce(
          ~w(bugfix_max_attempts bugfix_max_refixes bugfix_accept_deferred),
          sources,
          &Map.put_new(&2, &1, "default")
        ),
      else: sources
  end

  defp preflight_store_writable do
    if Store.Health.failed?() do
      {:error, {:preflight, [{:store_unwritable, Store.Health.status()}]}}
    else
      :ok
    end
  end

  defp preflight_store_capacity do
    {:ok, capacity} = store_capacity()

    case capacity.status do
      :ok ->
        :ok

      :refusing ->
        :telemetry.execute(
          [:speckit, :store, :capacity_refused],
          %{
            shortfall_bytes: capacity.shortfall_bytes,
            reclaimable_bytes: capacity.reclaimable_bytes
          },
          %{repo: Config.repo()}
        )

        {:error, {:preflight, [{:store_capacity, capacity}]}}
    end
  end

  defp resolve_features(opts, layout) do
    Keyword.get_lazy(opts, :features, fn -> load_backlog(layout) end)
  end

  defp store_features(features) do
    Enum.map(
      features,
      &%{
        feature_id: &1.id,
        slug: &1.slug,
        path: &1.path,
        number: &1.number,
        group: &1.group,
        created_at: &1.created_at,
        attachments: &1.attachments,
        issue: &1.issue,
        workflow: &1.workflow
      }
    )
  end

  defp layout_scope(%Layout{breakdown_root: nil}), do: :ad_hoc
  defp layout_scope(%Layout{in_repo_rel: rel}), do: {:breakdown, Path.basename(rel)}

  # FR-011: the loop's three knobs go through the single validator
  # (`Remediation.Settings.validate/1`, reached via the captured context so an
  # explicit opt, a recorded value and the live `Config` default all resolve the
  # same way) before any work starts. Refusals surface in the same
  # `{:error, {:preflight, problems}}` shape as every other launch refusal.
  # 070: the bugfix attempt limit, from a run option, the record or the file.
  # 072: the re-fix bound and the verify-after-merge opt-in are checked the same way; every
  # problem is reported at once.
  defp preflight_bugfix_limit(%RunContext{} = context) do
    problems =
      Enum.flat_map(
        [
          {context.bugfix_max_attempts, &Bugfix.valid_max_attempts?/1,
           :invalid_bugfix_max_attempts},
          {context.bugfix_max_refixes, &Bugfix.valid_max_refixes?/1, :invalid_bugfix_max_refixes},
          {context.bugfix_accept_deferred, &is_boolean/1, :invalid_bugfix_accept_deferred}
        ],
        fn
          {nil, _valid?, _tag} -> []
          {value, valid?, tag} -> if valid?.(value), do: [], else: [{tag, value}]
        end
      )

    if problems == [], do: :ok, else: {:error, {:preflight, problems}}
  end

  # 070: a run holding a bug fix records the limit it uses even when that is the default, so a
  # resume keeps it whatever the target file says by then. A spec-driven run records nothing.
  defp record_bugfix_limit(run_context, opts) do
    if features_workflow(opts) == :bugfix,
      do: %{
        run_context
        | bugfix_max_attempts: run_context.bugfix_max_attempts || Bugfix.default_max_attempts(),
          bugfix_max_refixes: run_context.bugfix_max_refixes || Bugfix.default_max_refixes(),
          bugfix_accept_deferred: run_context.bugfix_accept_deferred || false
      },
      else: run_context
  end

  defp preflight_remediation(run_context) do
    case Remediation.Settings.from_context(run_context) do
      {:ok, settings} -> {:ok, settings}
      {:error, reason} -> {:error, {:preflight, [reason]}}
    end
  end

  # 029, FR-001/FR-017: the interactive-clarify knobs go through the single
  # validator (`InteractiveClarify.Settings.from_context/1`), the same
  # preflight shape as remediation — refused before any store write.
  defp preflight_interactive_clarify(run_context) do
    case InteractiveClarify.Settings.from_context(run_context) do
      {:ok, settings} -> {:ok, settings}
      {:error, reason} -> {:error, {:preflight, [reason]}}
    end
  end

  # Repository-identity + Layout resolution (FR-011), once per run. `:layout`
  # lets a caller that already resolved one (a resume path rebuilding it from
  # the manifest's recorded segment+scope, T033, or `run_spec/2`'s ad-hoc
  # preflight) skip re-deriving it.
  defp preflight_layout(opts) do
    case Keyword.fetch(opts, :layout) do
      {:ok, %Layout{} = layout} ->
        {:ok, layout}

      :error ->
        repo = Config.repo()

        with {:ok, segment} <- RepoIdentity.resolve(repo),
             {:ok, scope} <- resolve_scope(opts, repo),
             {:ok, layout} <- Layout.build(repo, segment, scope),
             :ok <- Layout.ensure(layout) do
          {:ok, layout}
        else
          {:error, :no_origin} -> {:error, {:preflight, [{:no_origin, repo}]}}
          {:error, reason} -> {:error, {:preflight, [reason]}}
        end
    end
  end

  # T013/T023: an explicit `:scope` (run_spec/2's ad-hoc run) or `:slug`/
  # `:package` (an operator-selected breakdown package) always wins. Failing
  # that, the sole package directory under `specs/autonomous/breakdown/` is
  # selected automatically (FR-007); zero packages found falls back to the
  # pre-slug-selection placeholder scope (keeps a bare `:features`-supplying
  # caller — most unit tests, and any pre-012 flat-layout repo — working with
  # no explicit `:slug`); 2+ packages with none selected is genuinely
  # ambiguous and refused loud rather than guessed (FR-010).
  defp resolve_scope(opts, repo) do
    case Keyword.fetch(opts, :scope) do
      {:ok, scope} ->
        {:ok, scope}

      :error ->
        case Keyword.get(opts, :slug) || Keyword.get(opts, :package) do
          nil -> default_breakdown_scope(repo, Keyword.has_key?(opts, :features))
          slug -> {:ok, {:breakdown, slug}}
        end
    end
  end

  defp default_breakdown_scope(repo, explicit_features?) do
    dir = Path.join([repo, Config.specs_root(), "breakdown"])

    case package_slugs(dir) do
      [slug] -> {:ok, {:breakdown, slug}}
      [] -> {:ok, {:breakdown, Path.basename(Config.breakdown_dir())}}
      # An explicit `:features` list means no package is read from disk, so the
      # packages present do not make the run ambiguous: use the placeholder scope.
      _ when explicit_features? -> {:ok, {:breakdown, Path.basename(Config.breakdown_dir())}}
      slugs -> {:error, {:ambiguous_breakdown_package, slugs}}
    end
  end

  defp package_slugs(dir) do
    case File.ls(dir) do
      {:ok, names} -> names |> Enum.filter(&File.dir?(Path.join(dir, &1))) |> Enum.sort()
      {:error, _reason} -> []
    end
  end

  @doc """
  Start a run for exactly ONE feature described in free text — no breakdown
  backlog required (specs/001-single-spec-run). The id is auto-assigned and the
  slug derived (`SingleSpec.build/3`); the description is materialized as a
  one-off breakdown seed inside the feature's worktree so the existing
  `specify` phase reads it unchanged, then the feature runs as a wave of one
  through `run/1`. All safety behavior (clarify/analyze gates, supersession drain,
  containment, transcripts, worktree retention) is inherited from `run/1`
  unchanged.

  Options: same as `run/1`, plus:
    * `:repo`, `:ad_hoc_dir` — override target locations used to gather
      already-taken ids (tests; default `Config.repo/0`,
      `Layout.in_repo_rel(:ad_hoc)` joined onto `:repo`).
    * `:attachments` (feature 047) — a list of files (`path` or
      `{path, display_name}`) the specification is built from: images, PDFs and
      text (`.md .markdown .txt .csv .json`). Every file is validated before any
      side effect; on refusal the call returns
      `{:error, {:attachments, [%{file: name, reason: term}]}}` naming **every**
      bad file and creates no branch, worktree or run record. Accepted files are
      committed on the feature branch before the seed. Only `run_spec/2` takes
      this option; `run/1`, `resume/2` and `continue_run/1` refuse or ignore it.
    * `:issue` (feature 051) — a GitHub issue of the target repository (`42`,
      `"#42"` or its URL) the run starts from. The description becomes optional
      (`nil` is fine) and, when given, is kept as operator notes beside the
      issue. Every refusal returns `{:error, {:issue, reason}}` (or the existing
      `{:error, {:preflight, _}}` for a missing PR credential) before any
      worktree, branch or run record exists. Only `run_spec/2` and
      `preview_single_spec/2` take it; `run/1`, `resume/2` and `continue_run/1`
      never do — the link they use comes from the store.
    * `:issue_reader`, `:pr_state`, `:target_repo` — test seams for the issue
      read, the earlier-PR state read and the target repository match.

  When the caller injects `:runner` or `:executor` (test seam), the seed is
  **not** written — there is no real worktree to write it into.

  Returns `{:error, :empty_description}` for a `nil`/empty/whitespace-only
  description with no side effect, `{:error, {:preflight, problems}}` under the
  PR workflow if the remote/pack preflight fails, or the coordinator
  `on_start` tuple.
  """
  @spec run_spec(String.t() | nil, keyword()) ::
          GenServer.on_start()
          | {:error, :empty_description}
          | {:error, {:issue, term()}}
          | {:error, {:preflight, list()}}
          | {:error, term()}
  def run_spec(description, opts \\ []) do
    # Retired-option refusal precedes every side effect (Principle II) — even
    # the blank-description check, since a caller can be wrong about both at
    # once and this is the one that must never be masked by the other.
    with :ok <- reject_retired_opts(opts),
         {:ok, opts} <- normalize_harness_opt(opts),
         {:ok, workflow, opts} <- pop_workflow(opts) do
      case Keyword.pop(opts, :issue) do
        {nil, opts} -> run_spec_text(description, opts, workflow)
        {issue, opts} -> run_spec_issue(description, issue, opts, workflow)
      end
    end
  end

  defp run_spec_text(description, opts, workflow) do
    # Validate before gathering taken ids — an invalid description must cause
    # zero IO (no dir listing, no git call), not just zero run.
    if blank?(description) do
      {:error, :empty_description}
    else
      # 047: attachments are read and validated here, before any taken-id
      # gathering, branch, worktree or run record — a refusal names every bad
      # file and creates nothing. The bytes stay in memory (the executor
      # closure) until the worktree exists. `run/1` never sees the option.
      {attachment_inputs, opts} = Keyword.pop(opts, :attachments, [])

      with {:ok, {manifest, payloads}} <- Attachments.load(attachment_inputs) do
        case SingleSpec.build(description, gather_taken_ids(opts), opts) do
          {:error, :empty_description} = err ->
            err

          {:ok, feature} ->
            feature = %{feature | attachments: manifest, workflow: workflow}

            case spec_run_opts(opts, feature, description, payloads) do
              {:ok, run_opts} -> run(run_opts)
              {:error, _reason} = err -> err
            end
        end
      end
    end
  end

  @doc """
  Preview the `id`/`slug` `run_spec/2` would assign for `description`, without
  starting a run — backs the Trigger console view's single-spec live preview
  (FR-016). Same taken-id gathering and `SingleSpec` derivation `run_spec/2`
  uses internally; a blank description previews as `nil`.
  """
  @spec preview_single_spec(String.t() | nil, keyword()) ::
          {String.t(), String.t()}
          | nil
          | {:ok, %{id: String.t(), slug: String.t(), issue: pos_integer()}}
          | {:error, {:issue, term()} | {:preflight, list()}}
  def preview_single_spec(description, opts \\ []) do
    case Keyword.pop(opts, :issue) do
      {nil, opts} -> preview_text(description, opts)
      {issue, opts} -> preview_issue(issue, opts)
    end
  end

  defp preview_text(description, opts) do
    if blank?(description) do
      nil
    else
      case SingleSpec.build(description, gather_taken_ids(opts), opts) do
        {:ok, feature} -> {feature.id, feature.slug}
        {:error, :empty_description} -> nil
      end
    end
  end

  # 051: the issue chain, research.md R4. Every step before `SingleSpec.build/3`
  # is free of side effects: no taken-id listing, worktree, branch or record.
  defp run_spec_issue(description, issue_input, opts, workflow) do
    {attachment_inputs, opts} = Keyword.pop(opts, :attachments, [])

    with {:ok, ref} <- parse_issue_ref(issue_input),
         {:ok, {manifest, payloads}} <- Attachments.load(attachment_inputs) do
      # The duplicate check and the run record are not one atomic step; serialize
      # starts of the same issue so two callers cannot both pass the check.
      with_issue_lock(served_repo(opts), ref, fn ->
        with {:ok, start} <- issue_start(ref, opts),
             {:ok, feature} <- build_issue_feature(start, opts) do
          feature = %{feature | attachments: manifest, issue: start.link, workflow: workflow}
          seed = {:issue, start.issue, description}

          case spec_run_opts(opts, feature, seed, payloads) do
            {:ok, run_opts} -> run(run_opts)
            {:error, _reason} = err -> err
          end
        end
      end)
    end
  end

  defp with_issue_lock(repo, ref, fun) do
    number =
      case ref do
        {:number, n} -> n
        {:url, _given, n} -> n
      end

    key = {:autonomous_issue_start, RepoIdentity.partition(repo), number}

    case :global.trans({key, self()}, fun, [node()], 120) do
      :aborted -> {:error, {:issue, {:unreadable, :busy}}}
      result -> result
    end
  end

  defp preview_issue(issue_input, opts) do
    with {:ok, ref} <- parse_issue_ref(issue_input),
         {:ok, start} <- issue_start(ref, opts),
         {:ok, feature} <- build_issue_feature(start, opts) do
      {:ok, %{id: feature.id, slug: feature.slug, issue: start.link.number}}
    end
  end

  defp build_issue_feature(%{issue: issue}, opts) do
    title = if String.trim(issue.title) == "", do: "issue #{issue.number}", else: issue.title
    SingleSpec.build(title, gather_taken_ids(opts), opts)
  end

  defp parse_issue_ref(input) do
    case IssueRef.parse(input) do
      {:ok, ref} -> {:ok, ref}
      {:error, reason} -> {:error, {:issue, reason}}
    end
  end

  defp issue_start(ref, opts) do
    repo = served_repo(opts)

    with {:ok, target, number} <- issue_target(repo, ref, opts),
         :ok <- issue_credential(repo),
         :ok <- issue_duplicate(repo, number, opts),
         {:ok, issue, default_branch} <- read_issue(repo, target, number, opts) do
      {:ok, %{issue: issue, link: Issue.link(issue, default_branch)}}
    end
  end

  defp issue_target(repo, ref, opts) do
    with {:ok, target} <- target_repo(repo, opts) do
      case ref do
        {:number, n} ->
          {:ok, target, n}

        {:url, given, n} ->
          if IssueRef.same_repo?(given, target),
            do: {:ok, target, n},
            else: {:error, {:issue, {:other_repository, given, target}}}
      end
    end
  end

  defp target_repo(repo, opts) do
    case Keyword.get(opts, :target_repo) do
      %{} = target ->
        {:ok, target}

      nil ->
        remote = Config.pr_remote()

        case System.cmd("git", ["-C", repo, "remote", "get-url", remote], stderr_to_stdout: true) do
          {out, 0} ->
            case IssueRef.parse_remote(out) do
              {:ok, target} -> {:ok, target}
              {:error, reason} -> {:error, {:issue, reason}}
            end

          {out, _code} ->
            {:error, {:issue, {:unsupported_remote, "#{remote}: #{String.trim(out)}"}}}
        end
    end
  end

  # Only the PR half of the publishing preflight: reading an issue needs the
  # same `gh` login a pull request does, never the push credential.
  defp issue_credential(repo) do
    case PublishAuth.preflight(repo, Config.pr_remote()) do
      :ok ->
        :ok

      {:error, problems} ->
        case Enum.filter(problems, &match?({:publish_credential_missing, :pr, _}, &1)) do
          [] -> :ok
          pr -> {:error, {:preflight, pr}}
        end
    end
  end

  defp read_issue(repo, target, number, opts) do
    # Run `gh` in the repository the facade resolved, not `Config.repo/0`.
    reader =
      Keyword.get(opts, :issue_reader, fn t, n -> IssueReader.read(t, n, repo: repo) end)

    case reader.(target, number) do
      {:ok, %Issue{} = issue, default_branch} -> {:ok, issue, default_branch}
      {:error, reason} -> {:error, {:issue, reason}}
    end
  end

  defp issue_duplicate(repo, number, opts) do
    pr_state = Keyword.get(opts, :pr_state, &IssueReader.pr_state/1)

    case Query.issue_features(RepoIdentity.partition(repo), number) do
      {:ok, entries} ->
        case IssueGuard.blocking(entries, pr_state) do
          :ok -> :ok
          {:error, reason} -> {:error, {:issue, reason}}
        end

      {:error, reason} ->
        {:error, {:issue, {:unreadable, {:store, reason}}}}
    end
  end

  defp blank?(nil), do: true
  defp blank?(description) when is_binary(description), do: String.trim(description) == ""

  @doc """
  Live run snapshot (statuses, in-flight, spend, report). Gains `:awaiting`
  (029, contracts/facade-api.md Status) — `%{feature_id => %{round,
  max_rounds, started_at, deadline_at}}`, sourced from the persisted round
  rows rather than Coordinator state, so it reads correctly even across a
  restart. `%{}` when nothing is currently awaiting an answer.
  """
  @spec status() :: map()
  def status, do: Map.put(Coordinator.status(@coordinator), :awaiting, awaiting_snapshot())

  defp awaiting_snapshot do
    Map.new(pending_questions(), fn p ->
      {p.feature_id, Map.take(p, [:round, :max_rounds, :started_at, :deadline_at])}
    end)
  end

  @doc """
  Read-only listing of every worker currently registered for `repo`
  (default `Config.repo/0`) — FR-013. Answers "is anything in flight?"
  truthfully even with no live Coordinator (delegates to
  `Workers.in_flight/1`).
  """
  @spec workers(String.t()) :: [Autonomous.Workers.entry()]
  def workers(repo \\ Config.repo()) do
    Instance.assert_served!(repo)
    Workers.in_flight(RepoIdentity.partition(repo))
  end

  @doc "Print the live run status as a table (iex operator surface)."
  @spec print_status() :: :ok
  def print_status, do: status() |> Report.format_status() |> IO.puts()

  @doc """
  Every question currently awaiting an operator answer for `repo`'s current
  run (029, contracts/facade-api.md `pending_questions/0,1`). `[]` when
  nothing waits; never raises on an absent run.
  """
  @spec pending_questions(keyword()) :: [map()]
  def pending_questions(opts \\ []) do
    repo_id = RepoIdentity.partition(served_repo(opts))

    case Store.current_run_key(repo_id) do
      nil -> []
      run_key -> run_key |> Query.open_clarify_rounds() |> Enum.map(&pending_shape(run_key, &1))
    end
  end

  defp pending_shape({repo_id, run_id}, round) do
    %{
      feature_id: round.feature_id,
      spec_label: spec_label_for({repo_id, run_id}, round.feature_id),
      seq: round.seq,
      round: round.round,
      max_rounds: round.max_rounds,
      questions: NeedsHuman.rehydrate(round.questions),
      questions_raw: round.questions_raw,
      started_at: round.started_at,
      deadline_at: round.deadline_at
    }
  end

  defp spec_label_for(run_key, feature_id) do
    with {:ok, %{features: features}} <- Store.run(run_key),
         %{spec_number: n} when is_integer(n) <-
           Enum.find(features, &(&1.feature_id == feature_id)) do
      String.pad_leading(Integer.to_string(n), 3, "0")
    else
      _ -> nil
    end
  end

  @doc """
  Submit an operator answer to `feature_id`'s open interactive-clarify round
  `seq` (029, contracts/facade-api.md `answer/3,4`). `answers` is
  `%{"Q1" => "…"}` / a keyword list, or a plain string for a freeform round.
  `opts[:via]` is `:console | :iex` (default `:iex`), recorded as
  `answered_via`. Builds the `AnswerSet` from the round's own stored parse
  and refuses before any write (Principle II) — a second submission for an
  already-`:answered` (or otherwise closed) round refuses with
  `{:error, {:stale_round, outcome}}` and does nothing (SC-006).
  """
  @spec answer(String.t(), pos_integer(), map() | keyword() | String.t(), keyword()) ::
          :ok
          | {:error, :not_awaiting}
          | {:error, {:stale_round, atom()}}
          | {:error, {:missing_answer, String.t()}}
          | {:error, :empty_answer}
  def answer(feature_id, seq, answers, opts \\ []) do
    repo_id = RepoIdentity.partition(served_repo(opts))

    case Store.current_run_key(repo_id) do
      nil ->
        {:error, :not_awaiting}

      {repo_id, run_id} = run_key ->
        round_key = Ids.ordinal_id(repo_id, run_id, feature_id, seq)

        case Query.clarify_round(round_key) do
          {:ok, %{outcome: :open} = round} ->
            submit_answer(run_key, round_key, feature_id, round, answers, opts)

          {:ok, %{outcome: other}} ->
            {:error, {:stale_round, other}}

          {:error, :absent} ->
            {:error, :not_awaiting}
        end
    end
  end

  defp submit_answer(run_key, round_key, feature_id, round, raw_answers, opts) do
    questions = NeedsHuman.rehydrate(round.questions)

    with {:ok, answer_set} <- AnswerSet.build(questions, normalize_answers(raw_answers)) do
      via = Keyword.get(opts, :via, :iex)

      case Writer.answer_round(run_key, feature_id, %{
             seq: round.seq,
             answers: answer_set.answers,
             answered_via: via
           }) do
        :ok ->
          notify_clarify_workers(elem(run_key, 0), round_key)
          :ok

        {:error, _} = error ->
          error
      end
    end
  end

  defp normalize_answers(answers) when is_binary(answers), do: %{"*" => answers}

  defp normalize_answers(answers) when is_map(answers),
    do: Map.new(answers, fn {k, v} -> {to_string(k), v} end)

  defp normalize_answers(answers) when is_list(answers),
    do: Map.new(answers, fn {k, v} -> {to_string(k), v} end)

  # At most one registered worker per repository by construction (one
  # in-flight run at a time), but every registered pid is notified — a
  # harmless no-op wake-up for any that isn't the one waiting on this round.
  defp notify_clarify_workers(repo_id, round_key) do
    repo_id
    |> Workers.in_flight()
    |> Enum.each(&send(&1.pid, {:clarify_answered, round_key}))
  end

  @doc """
  Prepare a previously-escalated/halted feature for re-run after a human has
  resolved it. Removes the kept worktree (the human's clarifications stay
  committed on the feature branch); the next `run/1` reuses that branch and
  re-runs the feature's pipeline from the start (use `resume/2` to restart at
  the checkpointed phase instead).

  019 (contracts/parked-run.md § 3): when the repository has a `:parked` run,
  `:decision` (`:continue | :end`) is **required** — the worktree is freed
  and the escalation resolution recorded exactly as below, then dispatched to
  `continue_run/1` or `end_run/1`. Absent `:decision` refuses with `{:error,
  :decision_required}` and changes nothing (FR-019a — the system never picks
  on the operator's behalf). With no parked run, behaves exactly as before
  and `:decision` is not required/read.

  Returns `:ok`, `{:error, {:unknown_feature, id}}`, a git error, or (with a
  parked run) whatever `continue_run/1`/`end_run/1` returns.
  """
  @spec resolve(String.t(), keyword()) :: :ok | {:error, term()}
  def resolve(feature_id, opts \\ []) do
    case find_parked_run(opts) do
      {:error, :no_parked_run} ->
        resolve_worktree(feature_id, opts)

      {:ok, _run_key, _stopped_by} ->
        resolve_parked(feature_id, opts)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp resolve_parked(feature_id, opts) do
    case Keyword.fetch(opts, :decision) do
      :error ->
        {:error, :decision_required}

      {:ok, decision} when decision in [:continue, :end] ->
        with :ok <- resolve_worktree(feature_id, opts) do
          dispatch_decision(decision, Keyword.delete(opts, :decision))
        end

      {:ok, other} ->
        {:error, {:invalid_decision, other}}
    end
  end

  defp dispatch_decision(:continue, opts), do: continue_run(opts)
  defp dispatch_decision(:end, opts), do: end_run(opts)

  defp resolve_worktree(feature_id, opts) do
    features = Keyword.get_lazy(opts, :features, &load_backlog/0)

    case Enum.find(features, &(&1.id == feature_id)) do
      nil ->
        {:error, {:unknown_feature, feature_id}}

      feature ->
        resolve_store_escalation(feature_id)
        worktree = Worktree.locate(feature, opts)
        if File.dir?(worktree.path), do: Worktree.remove(worktree), else: :ok
    end
  end

  @doc """
  Continue a parked run (FR-019a) — the operator's choice to carry a stopped
  chain to completion, per contracts/parked-run.md § 4:

    1. Refuses `{:error, {:active_run, pid}}` when a live unfinished
       `Coordinator` is already running, unless `:force`.
    2. Locates the repository's `:parked` run; none ⇒ `{:error,
       :no_parked_run}`.
    3. Store capacity preflight (a continue starts new phases, which record).
    4. Every `resume/2` and `run/1` check, including the target-pack
       preflight, against the still-`:parked` run (035) — a refusal here
       writes nothing and leaves the run `:parked`.
    5. `Store.Writer.continue_run/1` — `:parked -> :in_flight`, same
       `run_id` (FR-020) — only once the checks above have passed, just
       before the stack tracker and Coordinator start. If those fail the run
       is re-parked (`Store.Writer.repark_run/2`) and the original error
       returned; if the re-park itself fails the result is
       `{:error, {:continue_restore_failed, reason, restore_error}}` and the
       run carries a `continue_restore_failure` annotation.
    6. Re-runs the stopping feature at its checkpointed phase — the exact
       machinery `resume/2` already uses for any escalated/halted/failed
       feature (`merge_resume_target/2` forces just that one feature back to
       `:pending`; every other restored feature keeps its reconciled
       status). Because that target always dispatches through the
       checkpoint-based executor (which ignores the stack's `base` and
       reuses/recreates its own branch), and every feature ordered before it
       is `:done` while everything after it stays `:pending`, the target is
       always the lowest-ordered `:pending` feature and releases first — so
       `StackTracker`'s `Config.pr_base()` seed never actually governs a
       release on a continue (contracts/parked-run.md step 7 is observably
       satisfied without threading an explicit override through
       `run_stacked/4`).

  Options: the same per-feature options `resume/2` takes (`:prompt`, `:from`,
  `:remediation_prompt`, `:remediation_model`, `:from_task_phase`, `:force`),
  plus every `run/1` option except the retired two.
  """
  @spec continue_run(keyword()) ::
          GenServer.on_start()
          | {:error, :no_parked_run}
          | {:error, {:active_run, pid()}}
          | {:error, {:continue_restore_failed, term(), term()}}
          | {:error, term()}
  def continue_run(opts \\ []) do
    # 039: refused first, ahead of the parked-run lookup, so a retired option
    # reads as itself even when there is no parked run (contracts/run-start.md § 1).
    with :ok <- reject_retired_opts(opts),
         :ok <- reject_issue_opt(opts),
         :ok <- reject_workflow_opt(opts),
         {:ok, opts} <- normalize_harness_opt(opts),
         :ok <- guard_active_run(opts),
         {:ok, run_key, stopped_by, stopped_reason} <- find_parked_run_snapshot(opts),
         :ok <- preflight_store_capacity() do
      # 035: nothing durable happens here any more. The `:parked -> :in_flight`
      # flip is deferred to `run_stacked/4`, after every refusal that can be
      # decided without writing, so a refused continue leaves the run `:parked`.
      snapshot = %{run_key: run_key, stopped_by: stopped_by, stopped_reason: stopped_reason}
      resume(stopped_by, Keyword.put(opts, :continue_parked, snapshot))
    end
  end

  @doc """
  Deliberately end a parked run (FR-019b) — the operator's choice to close a
  stopped chain out rather than continue it, per contracts/parked-run.md §
  5. One transaction: `:parked -> :completed`, `outcome:
  :ended_by_operator`, every still-`:pending` feature written
  `:never_started` (FR-016); `stopped_by`/`stopped_reason` are retained so
  the closed record still says what stopped the chain and why (FR-017).
  Releases nothing. Returns the closed run's summary. After it, `run/1` for
  the repository is accepted again — there is no parked run left to block
  it.
  """
  @spec end_run(keyword()) :: {:ok, map()} | {:error, :no_parked_run} | {:error, term()}
  def end_run(opts \\ []) do
    with {:ok, run_key, _stopped_by} <- find_parked_run(opts) do
      case Writer.end_run(run_key) do
        :ok ->
          with {:ok, detail} <- Store.run(run_key), do: {:ok, detail.run}

        {:error, :not_parked} ->
          {:error, :no_parked_run}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp find_parked_run(opts) do
    with {:ok, run_key, stopped_by, _stopped_reason} <- find_parked_run_snapshot(opts) do
      {:ok, run_key, stopped_by}
    end
  end

  defp find_parked_run_snapshot(opts) do
    repo = served_repo(opts)
    repo_id = RepoIdentity.partition(repo)

    case Store.parked_run(repo_id) do
      :none ->
        {:error, :no_parked_run}

      {:ok, %{run_id: run_id, stopped_by: stopped_by} = parked} ->
        {:ok, {repo_id, run_id}, stopped_by, Map.get(parked, :stopped_reason)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Records the escalation's resolution (018, FR-026) against the feature's
  # current in-flight run, if one has an unresolved escalation open for it —
  # a silent no-op with nothing to resolve or no store-backed run (most unit
  # tests calling this facade directly).
  defp resolve_store_escalation(feature_id) do
    case current_run_key() do
      nil -> :ok
      run_key -> resolve_open_escalation(Store.run(run_key), feature_id)
    end
  end

  defp resolve_open_escalation({:ok, detail}, feature_id) do
    feature_record = Enum.find(detail.features, &(&1.feature_id == feature_id))
    escalation = feature_record && Enum.find(feature_record.escalations, &(&1.resolution == nil))
    if escalation, do: Store.resolve_escalation(escalation.id, %{resolved_at: DateTime.utc_now()})
    :ok
  end

  defp resolve_open_escalation(_error, _feature_id), do: :ok

  @doc """
  Restart a previously-escalated/halted feature at its checkpointed phase,
  reusing (or recreating from) its existing branch — the mid-pipeline
  counterpart to `resolve/1`'s full restart. Identity (`slug`/`path`) is
  recovered from the checkpoint itself when no explicit/backlog feature is
  supplied, so `resume(id)` alone is sufficient — no hand-typed `%Feature{}`,
  no loadable backlog required (FR-001..004). An explicit/backlog feature for
  the id still wins over checkpoint identity when both exist. Every unsafe
  precondition returns a distinct `{:error, …}` and starts no run: unknown
  feature id (neither an explicit/backlog feature nor checkpoint identity),
  missing or corrupt checkpoint, or a checkpoint phase (or `:from` override)
  that isn't a real pipeline phase.

  Options: same as `run/1` (`:features`, `:runner`, `:owner`, …, passed
  through unchanged; `:pr_workflow`/`:max_concurrency` are retired and
  refused, same as `run/1`), plus:

    * `:prompt` — operator guidance note carried into the resumed phase as
      `resume_prompt`; omitted/`nil` runs the phase with no note.
    * `:from` — override the start phase; takes precedence over the
      checkpoint's stored `last_phase`.
    * `:remediation_prompt` — operator correction instruction (feature 013).
      **Non-blank** ⇒ a single remediation step runs and completes before the
      target phase, letting the model fix what a read-only gate (e.g.
      `analyze`) only evaluates. **Blank**/absent (default) ⇒ no step; the
      resume is byte-identical to today's.
    * `:remediation_model` — model alias (`"opus"`/`"sonnet"`) for the
      remediation step only; `nil` defaults to `Config.model_for(start_phase)`.
      An unknown alias returns `{:error, {:unknown_model, alias}}` and starts
      no run. Independent of the target phase's own model routing and of
      `:prompt` (FR-010/FR-011).
    * `:from_task_phase` — an explicit starting task-phase (ordinal
      `pos_integer()` or `TaskPhaseRef.t()`) for a chunked `implement` resume,
      overriding the checkpoint's recorded `implement_chunk` position
      (checkpoint-implement-chunk.md §3-4). Honoured only when the resolved
      `start_phase == :implement`; ignored otherwise. `resume/2` always sets
      `reset_implement_sessions: true` on `FeatureRunner.run/2` regardless of
      whether this option is given (FR-013b — resuming is an explicit human
      grant of more session budget).
    * `:force` — proceed despite a live unfinished run, matching
      `resume_run/1`'s option of the same name (016, FR-010a); default
      `false`.

  Also reapplies the run-shaping context (`plan_stack`, `pr_base`,
  `pr_remote`, the five `auto_remediation*` keys) the checkpoint
  recorded at the original run's start (FR-006), so the resumed run
  re-executes under its original shape without the caller re-declaring it.
  Precedence (fixed, documented once): **explicit resume opt > recorded
  checkpoint context > live Config/default** (FR-007) — falls back to live
  `Config` and logs which settings fell back (FR-008). 019: every resume
  routes through the stacked executor path — one feature at a time,
  preflight, stacking, and PR-on-`:done` are always preserved (FR-009). A
  caller-supplied `:runner` or `:executor` still wins over the injected
  strategy (test seam). See `specs/005-resume-facade/contracts/resume.md` and
  `specs/007-resume-self-sufficient/contracts/resume.md`.

  **016 — whole-run continuation**: `resume/2` no longer starts a run
  containing only the named feature. It restores the *entire* recorded run
  (every feature the manifest still names), reconciles each restored feature
  against durable evidence (`Recovery.reconcile_run/2`, reused from 014), and
  applies every option above to the **named feature only** — every other
  restored feature keeps its reconciled status and dispatches (or stays put)
  exactly as `resume_run/1` already would. See
  `specs/016-resume-backlog-scope/contracts/resume-scope.md`. A live
  unfinished run refuses with `{:error, {:active_run, pid}}` (FR-010a) before
  anything else is read. With no readable manifest, behaviour is unchanged
  from pre-016 — a single-feature run (FR-009, D8).
  """
  @spec resume(String.t(), keyword()) ::
          GenServer.on_start()
          | {:error, {:unknown_feature, String.t()}}
          | {:error, :no_checkpoint}
          | {:error, :corrupt_checkpoint}
          | {:error, {:unknown_phase, term()}}
          | {:error, {:unknown_model, String.t()}}
          | {:error, {:active_run, pid()}}
          | {:error, {:publish_only, String.t()}}
  def resume(feature_id, opts \\ []) do
    remediation_model = Keyword.get(opts, :remediation_model)

    with :ok <- reject_retired_opts(opts),
         :ok <- reject_issue_opt(opts),
         :ok <- reject_workflow_opt(opts),
         {:ok, opts} <- normalize_harness_opt(opts),
         :ok <- guard_active_run(opts),
         {:ok, run_key, detail} <- read_resume_run(opts),
         {:ok, feature_record} <- find_feature_record(detail, feature_id),
         {:ok, feature} <- resolve_identity(feature_id, feature_record, opts),
         {:ok, route} <-
           resolve_resume_route(feature_id, feature_record, opts, remediation_model) do
      dispatch_resume_route(route, feature_id, feature, run_key, detail, opts, remediation_model)
    end
  end

  # 027 US1: a feature whose stored row is `:failed` with a publish reason
  # (contracts/publish-outcome.md §4) never re-runs a phase — its worktree
  # output is already good, only the publish step failed. Any option that
  # implies a phase re-run refuses loudly (SC-006) rather than silently
  # ignoring it.
  defp resolve_resume_route(feature_id, feature_record, opts, remediation_model) do
    if publish_failed_record?(feature_record) do
      resolve_publish_only_route(feature_id, opts)
    else
      workflow = Map.get(feature_record, :workflow) || :sdd

      with {:ok, start_phase} <-
             resolve_start_phase(feature_record.checkpoint, opts, workflow),
           {:ok, _resolved} <- Config.remediation_model(start_phase, remediation_model) do
        {:ok, {:phase, start_phase}}
      end
    end
  end

  defp publish_failed_record?(%{status: :failed, terminal_reason: {:publish_failed, _, _}}),
    do: true

  defp publish_failed_record?(_feature_record), do: false

  @publish_only_blocking_opts [
    :from,
    :prompt,
    :from_task_phase,
    :remediation_prompt,
    :remediation_model
  ]

  defp resolve_publish_only_route(feature_id, opts) do
    if Enum.any?(@publish_only_blocking_opts, &Keyword.has_key?(opts, &1)) do
      {:error, {:publish_only, feature_id}}
    else
      {:ok, :publish_only}
    end
  end

  defp dispatch_resume_route(
         {:phase, start_phase},
         feature_id,
         feature,
         run_key,
         detail,
         opts,
         remediation_model
       ) do
    {merged_opts, fell_back} = merge_recorded(opts, detail.settings)
    log_context_fallback(feature_id, fell_back)

    run_context = RunContext.capture(merged_opts)
    prompt = Keyword.get(opts, :prompt)
    remediation_prompt = Keyword.get(opts, :remediation_prompt)
    start_task_phase = task_phase_override(start_phase, opts)

    with {:ok, scope} <- restore_run_scope(detail, merged_opts) do
      scope = merge_resume_target(scope, feature)

      scope.merged_opts
      |> maybe_put_layout(detail.run.layout)
      |> Keyword.put(:features, scope.features)
      |> Keyword.put(:statuses, dispatch_statuses(scope.statuses, scope.resume_phases))
      |> Keyword.put(:run_key, run_key)
      |> inject_resume_scope_strategy(
        feature.id,
        start_phase,
        prompt,
        remediation_prompt,
        remediation_model,
        run_context,
        detail.run.layout,
        scope.layout,
        start_task_phase,
        scope.resume_phases,
        run_key
      )
      |> run()
    end
  end

  defp dispatch_resume_route(
         :publish_only,
         feature_id,
         feature,
         run_key,
         detail,
         opts,
         _remediation_model
       ) do
    {merged_opts, fell_back} = merge_recorded(opts, detail.settings)
    log_context_fallback(feature_id, fell_back)

    run_context = RunContext.capture(merged_opts)

    with {:ok, scope} <- restore_run_scope(detail, merged_opts) do
      scope = merge_resume_target(scope, feature)

      scope.merged_opts
      |> maybe_put_layout(detail.run.layout)
      |> Keyword.put(:features, scope.features)
      |> Keyword.put(:statuses, dispatch_statuses(scope.statuses, scope.resume_phases))
      |> Keyword.put(:run_key, run_key)
      |> inject_publish_only_strategy(
        feature.id,
        run_key,
        scope.layout,
        scope.resume_phases,
        run_context
      )
      |> run()
    end
  end

  # Same caller-`:runner`/`:executor` precedence as `inject_resume_scope_strategy/12`.
  # The target executor never runs a phase session (SC-006): it just notifies
  # `:done` with reason `:republish`, so `run_stacked/4`'s `pr_notify` wrapper
  # drives the ordinary publish path (§1-§2) against the base the restored
  # chain resolves.
  defp inject_publish_only_strategy(
         opts,
         target_id,
         run_key,
         scope_layout,
         resume_phases,
         run_context
       ) do
    if Keyword.has_key?(opts, :runner) or Keyword.has_key?(opts, :executor) do
      opts
    else
      target_executor = fn feature, _base, notify ->
        Workers.spawn(run_key, feature.id, fn -> notify.(feature.id, :done, :republish) end)
        :ok
      end

      Keyword.put(
        opts,
        :executor,
        split_resume_executor(
          target_id,
          target_executor,
          run_context,
          scope_layout,
          resume_phases,
          run_key
        )
      )
      |> Keyword.put(:verify_target, true)
    end
  end

  defp find_feature_record(detail, feature_id) do
    case Enum.find(detail.features, &(&1.feature_id == feature_id)) do
      nil -> {:error, :no_checkpoint}
      feature_record -> {:ok, feature_record}
    end
  end

  # 018: `record` is `Store.Query.run/1`'s run-detail map — reconciles every
  # feature against durable evidence (`Recovery.reconcile_run/2`), restores
  # the `Ledger`'s committed spend from the run's `speckit_cost_entry`
  # roll-up (T040 — attributable across a resume, not a single recorded
  # scalar), and reapplies the recorded run-shaping context. `opts` may
  # already carry context overrides (e.g. resume/2's own context merge) —
  # `RunContext.merge/2` never overrides a key already present, so merging
  # again here is idempotent.
  # A resume starts new phases, which record — refused on the same capacity
  # basis as a fresh `run/1` (contracts/capacity-and-prune.md § What a
  # refusal does and does not block), before any state mutation
  # (`restore_ledger/1`) below.
  defp restore_run_scope(detail, opts) do
    with :ok <- preflight_store_capacity(),
         {:ok, %{statuses: statuses, resume_phases: resume_phases}, opts} <-
           reconcile_for_scope(detail, opts) do
      features = Enum.map(detail.features, &Recovery.to_feature/1)
      restore_ledger(detail.cost_entries)

      layout = Keyword.get(opts, :layout) || detail.run.layout

      {merged_opts, fell_back} = merge_recorded(opts, detail.settings)
      log_context_fallback("run", fell_back)

      run_context = RunContext.capture(merged_opts)

      {:ok,
       %{
         features: features,
         statuses: statuses,
         resume_phases: resume_phases,
         layout: layout,
         run_context: run_context,
         merged_opts: merged_opts
       }}
    end
  end

  # 035: a continue reconciles read-only (`Recovery.plan_run/2`) and carries
  # the corrections to apply in its marker; `run_stacked/4` writes them only
  # once the attempt has won the flip. Every other caller reconciles and
  # writes in one step, as before.
  defp reconcile_for_scope(detail, opts) do
    case Keyword.fetch(opts, :continue_parked) do
      {:ok, marker} ->
        with {:ok, plan} <- Recovery.plan_run(detail) do
          marker = Map.put(marker, :corrections, plan.report.features)
          {:ok, plan, Keyword.put(opts, :continue_parked, marker)}
        end

      :error ->
        with {:ok, plan} <- Recovery.reconcile_run(detail), do: {:ok, plan, opts}
    end
  end

  # T040: seed from the run's cost-entry roll-up (attributable per boundary)
  # instead of a single recorded scalar — idempotent/monotonic via
  # `Ledger.restore/2` regardless of how many times a resume attempt sums it.
  defp restore_ledger(cost_entries) do
    total = Enum.reduce(cost_entries, 0.0, &(&1.amount_usd + &2))

    shares =
      Enum.reduce(cost_entries, %{}, fn entry, acc ->
        kind = if Map.get(entry, :kind) in [:tokens, :estimate], do: entry.kind, else: :actual
        Map.update(acc, kind, entry.amount_usd, &(&1 + entry.amount_usd))
      end)

    Ledger.restore_shares(Ledger, shares)
    Ledger.restore(Ledger, total)
  end

  # T009 (contracts/resume-scope.md steps 8-9): append the target feature
  # when the restored set omits it (FR-008); force its seed status to
  # :pending; delete it from resume_phases so the operator's resolved start
  # phase (D2) governs instead of the reconciled one.
  defp merge_resume_target(scope, feature) do
    features =
      if Enum.any?(scope.features, &(&1.id == feature.id)) do
        scope.features
      else
        scope.features ++ [feature]
      end

    %{
      scope
      | features: features,
        statuses: Map.put(scope.statuses, feature.id, :pending),
        resume_phases: Map.delete(scope.resume_phases, feature.id)
    }
  end

  # T010 (contracts/resume-scope.md "Dispatch matrix"): the target id
  # dispatches through today's byte-identical resume_executor/8 (G5); every
  # other restored feature dispatches through resume_run/1's existing
  # checkpoint-driven dispatch_resume/7.
  defp split_resume_executor(
         target_id,
         target_executor,
         run_context,
         layout,
         resume_phases,
         run_key
       ) do
    fn feature, base, notify ->
      if feature.id == target_id do
        target_executor.(feature, base, notify)
      else
        Workers.spawn(run_key, feature.id, fn ->
          dispatch_resume(feature, base, notify, run_context, layout, resume_phases, run_key)
        end)

        :ok
      end
    end
  end

  # A caller-supplied :runner/:executor still wins (test seam), same
  # precedence as inject_resume_run_strategy/5. `target_layout` and
  # `scope_layout` both come from the same store `run.layout` (018 collapses
  # what were once two possibly-different rebuilds into one, since both the
  # target and every other restored feature read the same run record). 019:
  # every resume routes through the stacked executor path — there is no
  # runner-only alternative left to branch on.
  defp inject_resume_scope_strategy(
         opts,
         target_id,
         start_phase,
         prompt,
         remediation_prompt,
         remediation_model,
         run_context,
         target_layout,
         scope_layout,
         start_task_phase,
         resume_phases,
         run_key
       ) do
    if Keyword.has_key?(opts, :runner) or Keyword.has_key?(opts, :executor) do
      opts
    else
      target_executor =
        resume_executor(
          start_phase,
          prompt,
          remediation_prompt,
          remediation_model,
          run_context,
          target_layout,
          start_task_phase,
          run_key
        )

      Keyword.put(
        opts,
        :executor,
        split_resume_executor(
          target_id,
          target_executor,
          run_context,
          scope_layout,
          resume_phases,
          run_key
        )
      )
      |> Keyword.put(:verify_target, true)
    end
  end

  # FR-021/checkpoint-implement-chunk.md §3: an explicit `:from_task_phase`
  # only means something for a chunked `implement` resume — any other
  # resolved start phase has no chunk loop to steer, so the override is
  # dropped rather than silently carried into an unrelated phase.
  defp task_phase_override(:implement, opts), do: Keyword.get(opts, :from_task_phase)
  defp task_phase_override(_start_phase, _opts), do: nil

  defp maybe_put_layout(opts, nil), do: opts
  defp maybe_put_layout(opts, %Layout{} = layout), do: Keyword.put_new(opts, :layout, layout)

  @doc """
  Detect & report a resumable run without starting any work (FR-008, SC-006).
  Safe to call on boot. Looks up `repo_id`'s current in-flight store run
  (018) and classifies it: a summary map — plus `gap_possible?`, `true` when
  a persistence-failure drain left the record incomplete (FR-010a) — when at
  least one feature is non-terminal (interrupted or never-released), `:none`
  when every feature is `:done` or a gate divert, or a loud error on a
  missing/damaged run record.

  See `specs/009-crash-recovery/contracts/resume_run.md`.
  """
  @spec resumable(String.t()) ::
          {:ok,
           %{
             report: Recovery.Report.t(),
             statuses: %{String.t() => Feature.status()},
             resume_phases: %{String.t() => Pipeline.phase()},
             gap_possible?: boolean()
           }}
          | :none
          | {:error, :no_manifest}
          | {:error, :corrupt_manifest}
          | {:error, term()}
  def resumable(repo_id) do
    Instance.assert_served!(repo_id)

    case Store.current_run_key(repo_id) do
      nil ->
        {:error, :no_manifest}

      run_key ->
        case Store.run(run_key) do
          {:error, {:damaged, _key, _reason}} -> {:error, :corrupt_manifest}
          {:error, reason} -> {:error, reason}
          {:ok, detail} -> resumable_from_detail(detail)
        end
    end
  end

  defp resumable_from_detail(detail) do
    if resumable_detail?(detail) do
      with {:ok, reconciled} <- Recovery.reconcile_run(detail) do
        {:ok, Map.put(reconciled, :gap_possible?, not detail.run.record_complete?)}
      end
    else
      :none
    end
  end

  defp resumable_detail?(%{features: features}) do
    Enum.any?(
      features,
      &(&1.status not in [:done, :escalated, :halted, :failed, :ended_by_supersession])
    )
  end

  @doc "`resumable/1` for the configured `Config.repo/0`."
  @spec resumable_run() ::
          {:ok,
           %{
             report: Recovery.Report.t(),
             statuses: %{String.t() => Feature.status()},
             resume_phases: %{String.t() => Pipeline.phase()},
             gap_possible?: boolean()
           }}
          | :none
          | {:error, :no_manifest}
          | {:error, :corrupt_manifest}
          | {:error, term()}
  def resumable_run do
    resumable(RepoIdentity.partition(Config.repo()))
  end

  @doc """
  A repository's runs, most recent first, successful and unsuccessful alike
  (018, FR-021, US2). Never loads transcript content (FR-036, SC-009).

  Options: `:repo` (default `Config.repo/0`), `:outcome` (atom or list —
  FR-024), `:feature` (feature id — every run in which it appears, FR-024),
  `:limit`, `:before` (run_id, for paging). An unknown repository returns
  `{:ok, []}` — an empty history, not an error (US2 acceptance 4).
  """
  @spec run_history(keyword()) :: {:ok, [map()]} | {:error, term()}
  def run_history(opts \\ []) do
    repo = served_repo(opts)
    repo_id = RepoIdentity.partition(repo)
    Store.runs(repo_id, Keyword.take(opts, [:outcome, :feature, :limit, :before]))
  end

  @doc """
  Reconstruct and continue a crashed run from the durable store run record
  (018, FR-006/007). `:done` and gate-diverted (`:escalated`/`:halted`/
  `:failed`) features are kept as-is and never re-run (SC-002, FR-015);
  every other feature is reconciled against durable evidence and released in
  dependency-and-cap order — a checkpointed feature resumes at its
  checkpoint's recorded phase (reusing feature 007's `resume/2` machinery); a
  never-started feature runs fresh from `Pipeline.first()`.

  Restores the `Ledger`'s committed spend from the run's cost-entry roll-up
  (FR-012, T040) before any wave releases, and reapplies the run's recorded
  run-shaping context (`RunContext.merge/2` precedence: explicit opt >
  recorded > live Config) so the resumed run continues under its original
  shape (FR-007). Continues the same `run_id` — never opens a new run.

  Options: same as `run/1`, plus:
    * `:force` — proceed even if a different `Coordinator` is already alive
      with an unfinished run (default `false` — refuses without it, FR-017).

  Returns `{:error, :no_manifest}` / `{:error, :corrupt_manifest}` on a
  missing/damaged run record, or `{:error, {:active_run, pid}}` when a live
  unfinished run is present and `:force` was not given — every failure starts
  no work (Principle II).

  See `specs/009-crash-recovery/contracts/resume_run.md`.
  """
  @spec resume_run(keyword()) ::
          GenServer.on_start()
          | {:error, :no_manifest}
          | {:error, :corrupt_manifest}
          | {:error, {:active_run, pid()}}
  def resume_run(opts \\ []) do
    with :ok <- reject_retired_opts(opts),
         :ok <- reject_issue_opt(opts),
         :ok <- reject_workflow_opt(opts),
         {:ok, opts} <- normalize_harness_opt(opts),
         :ok <- guard_active_run(opts),
         {:ok, run_key, detail} <- read_resume_run(opts),
         {:ok, scope} <- restore_run_scope(detail, opts) do
      scope.merged_opts
      |> maybe_put_layout(scope.layout)
      |> Keyword.put(:features, scope.features)
      |> Keyword.put(:statuses, dispatch_statuses(scope.statuses, scope.resume_phases))
      |> Keyword.put(:run_key, run_key)
      |> inject_resume_run_strategy(
        scope.run_context,
        scope.layout,
        scope.resume_phases,
        run_key
      )
      |> run()
    end
  end

  @doc """
  Preview, or (with `:confirm`) write, a repaired run record for a
  repository whose recorded scope was narrowed by the defect this feature
  closes (016 US3, FR-016-020). Unions the (possibly narrowed) store run
  record's features with the backlog on disk plus per-feature durable
  evidence (`Recovery.Rebuild.propose/3`) and returns the proposal. Never
  runs a phase, never spends, never starts a `Coordinator`.

  Options:
    * `:confirm` — `true` persists the union rule through the store: every
      feature the union names but the store never recorded (`kind:
      :absent_from_record`) is added via `Store.Writer.add_features/2`
      (`:pending`), and any feature genuine evidence proved `:done` that the
      store hadn't yet recorded as terminal is persisted the same way
      `reconcile_run/2` does — and returns `{:ok, :written, proposal}`;
      default `false` previews only, with **no durable effect** (FR-019a).
    * `:backlog_root` — override the backlog source (default the run's
      layout's `breakdown_root`).
    * `:layout` — test seam; overrides the run's recorded layout.
    * `:git` / `:remote` — forwarded to `Recovery.Evidence.collect/3`.
    * `:writer` — module implementing `Store.Writer`'s write API (test seam;
      default `Store.Writer`).

  Refuses with no write when: there is no run record (`{:error,
  :no_manifest}`); the record is damaged (`{:error, :corrupt_manifest}`); or
  the backlog cannot be loaded — missing directory, or (pre-019 backlog)
  numerically duplicate numbers — (`{:error, {:backlog, reason}}`, catching
  `Backlog.load!/1`'s raises at this boundary rather than propagating them
  into an operator session).

  Never runs automatically inside `resume/2`/`resume_run/1` — operator-
  invoked only (FR-019). See
  `specs/016-resume-backlog-scope/contracts/record-recovery.md`.
  """
  @spec recover_record(keyword()) ::
          {:ok, Recovery.Rebuild.proposal()}
          | {:ok, :written, Recovery.Rebuild.proposal()}
          | {:error, :no_manifest}
          | {:error, :corrupt_manifest}
          | {:error, {:backlog, term()}}
  def recover_record(opts \\ []) do
    with {:ok, run_key, detail} <- read_current_run() do
      layout = Keyword.get(opts, :layout) || detail.run.layout

      with {:ok, backlog} <- load_recovery_backlog(layout, opts),
           {:ok, proposal} <-
             Recovery.Rebuild.propose(detail, backlog, recovery_propose_opts(opts)) do
        maybe_write_recovered_record(run_key, proposal, opts)
      end
    end
  end

  @doc """
  Store capacity snapshot (018, contracts/capacity-and-prune.md § Capacity):
  measures via `Store.Query.capacity/0`, decides via `Store.Capacity.check/1`,
  and estimates `reclaimable_bytes` via `Store.Prune.plan/3` over
  `Store.Query.runs/2` for the configured repo. Backs the run-start capacity
  preflight (FR-031b) and the console's capacity banner.
  """
  @spec store_capacity() :: {:ok, map()}
  def store_capacity do
    %{used_bytes: used_bytes, transcript_bytes: transcript_bytes} = Store.capacity()
    capacity_bytes = Config.store_capacity_bytes()
    headroom_bytes = Config.store_headroom_bytes()
    reclaimable_bytes = reclaimable_bytes(capacity_bytes, headroom_bytes)

    {status, shortfall_bytes} =
      case Capacity.check(%{
             used_bytes: used_bytes,
             capacity_bytes: capacity_bytes,
             headroom_bytes: headroom_bytes,
             reclaimable_bytes: reclaimable_bytes
           }) do
        :ok -> {:ok, nil}
        {:refuse, refusal} -> {:refusing, refusal.shortfall_bytes}
      end

    {:ok,
     %{
       used_bytes: used_bytes,
       transcript_bytes: transcript_bytes,
       capacity_bytes: capacity_bytes,
       headroom_bytes: headroom_bytes,
       status: status,
       shortfall_bytes: shortfall_bytes,
       reclaimable_bytes: reclaimable_bytes
     }}
  end

  defp reclaimable_bytes(_capacity_bytes, _headroom_bytes) do
    case build_prune_plan([]) do
      {:ok, _repo_id, plan} -> plan.bytes_reclaimable
      {:error, _} -> 0
    end
  end

  # Shared by `reclaimable_bytes/2`, `prune_preview/1`, and `prune/1`:
  # `Store.runs/2`'s summaries plus each non-damaged run's real byte figure
  # (`Store.run_bytes/1` — its transcripts' recorded bytes plus a fixed
  # per-row estimate for its control rows, contracts/capacity-and-prune.md §
  # Prune rule 5), fed to the pure `Prune.plan/3`.
  defp build_prune_plan(opts) do
    repo = served_repo(opts)
    repo_id = RepoIdentity.partition(repo)

    case Store.runs(repo_id) do
      {:ok, summaries} ->
        boundary = prune_boundary(opts, repo_id)

        protected =
          summaries
          |> Enum.filter(&resumable_summary?/1)
          |> Enum.map(& &1[:run_id])

        run_summaries =
          summaries
          |> Enum.reject(&Map.get(&1, :damaged, false))
          |> Enum.map(fn s ->
            %{
              run_id: s.run_id,
              state: s.state,
              ended_at: s.ended_at,
              bytes: Store.run_bytes({repo_id, s.run_id})
            }
          end)

        {:ok, repo_id, Prune.plan(run_summaries, boundary, protected)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp prune_boundary(opts, repo_id) do
    case Keyword.get(opts, :before) do
      nil ->
        DateTime.utc_now()

      %DateTime{} = boundary ->
        boundary

      run_id when is_binary(run_id) ->
        run_id_boundary(repo_id, run_id)
    end
  end

  defp run_id_boundary(repo_id, run_id) do
    case Store.run({repo_id, run_id}) do
      {:ok, %{run: %{ended_at: %DateTime{} = ended_at}}} -> ended_at
      {:ok, %{run: %{started_at: %DateTime{} = started_at}}} -> started_at
      _ -> DateTime.utc_now()
    end
  end

  @doc """
  Preview what pruning `opts[:before]` would remove and how much it would
  reclaim, performing nothing (018, FR-031e). Options: `:repo`, `:before` (a
  `DateTime` or a run_id boundary — defaults to now, i.e. everything ended so
  far). An in-flight or resumable run is never removable regardless of
  boundary and is reported in `retained` with its reason, never silently
  skipped (contracts/capacity-and-prune.md § Prune).
  """
  @spec prune_preview(keyword()) :: {:ok, Prune.plan()} | {:error, term()}
  def prune_preview(opts \\ []) do
    with {:ok, _repo_id, plan} <- build_prune_plan(opts), do: {:ok, plan}
  end

  @doc """
  Prune runs at or before a boundary — the only mechanism in the system that
  removes recorded state (018, FR-031a). Requires `opts[:confirm] == true`;
  otherwise refuses with `{:error, :confirmation_required}` and performs
  nothing. Deletes each removable run in its own transaction
  (`Store.Writer.prune_run/1`), so a transcript can never be pruned out of
  step with the phase attempt it belongs to (FR-035). Options: same as
  `prune_preview/1`, plus `:confirm`.
  """
  @spec prune(keyword()) ::
          {:ok, %{removed: [String.t()], bytes_reclaimed: non_neg_integer()}} | {:error, term()}
  def prune(opts \\ []) do
    # Refuse a foreign repository even before the confirmation check (031).
    _ = served_repo(opts)

    if Keyword.get(opts, :confirm, false) do
      with {:ok, repo_id, plan} <- build_prune_plan(opts) do
        {removed, bytes_reclaimed} = prune_removable(repo_id, plan.removable)

        :telemetry.execute(
          [:speckit, :store, :pruned],
          %{bytes_reclaimed: bytes_reclaimed},
          %{repo_id: repo_id, removed: removed}
        )

        {:ok, %{removed: removed, bytes_reclaimed: bytes_reclaimed}}
      end
    else
      {:error, :confirmation_required}
    end
  end

  defp prune_removable(repo_id, removable) do
    {removed, bytes_reclaimed} =
      Enum.reduce(removable, {[], 0}, fn %{run_id: run_id, bytes: bytes}, {ids, total} ->
        case Store.prune_run({repo_id, run_id}) do
          :ok -> {[run_id | ids], total + bytes}
          {:error, _reason} -> {ids, total}
        end
      end)

    {Enum.reverse(removed), bytes_reclaimed}
  end

  defp resumable_summary?(%{damaged: true}), do: true

  defp resumable_summary?(summary) do
    summary.state == :in_flight or
      Enum.any?(summary.feature_statuses, fn {_id, status} -> status in [:escalated, :halted] end)
  end

  @doc """
  Write exactly one self-describing JSON export of `run_id` to `path` (018,
  contracts/export-format.md). Read-only: modifies, locks, and prunes
  nothing, and is available mid-run and under a capacity refusal (FR-032c).
  """
  @spec export_run(String.t(), String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def export_run(run_id, path, opts \\ []) do
    repo = served_repo(opts)
    repo_id = RepoIdentity.partition(repo)

    with {:ok, detail} <- Store.run({repo_id, run_id}) do
      input = %{
        exported_at: DateTime.utc_now(),
        app_version: Application.spec(:autonomous, :vsn) |> to_string(),
        schema_version: Migrations.current_version(),
        repo_id: repo_id,
        origin: origin_for(repo),
        run: detail.run,
        settings: detail.settings,
        sources: detail.sources,
        amendments: detail.amendments,
        cost_entries: detail.cost_entries,
        features: Enum.map(detail.features, &feature_export/1)
      }

      case File.write(path, Export.encode(input)) do
        :ok -> {:ok, path}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  # The export's "origin" field is the canonicalized remote (FR-032b's
  # self-contained record), not the store's derived `repo_id` segment.
  defp origin_for(repo) do
    case System.cmd("git", ["-C", repo, "remote", "get-url", "origin"], stderr_to_stdout: true) do
      {out, 0} ->
        case out |> String.trim() |> RepoIdentity.canonicalize() do
          {:ok, canonical} -> canonical
          :error -> nil
        end

      {_out, _status} ->
        nil
    end
  end

  defp feature_export(f) do
    Map.put(f, :phase_attempts, Enum.map(f.phase_attempts, &phase_attempt_export/1))
  end

  defp phase_attempt_export(attempt) do
    transcript =
      case Store.transcript(attempt.attempt_id) do
        {:ok, transcript} -> transcript
        {:error, _} -> nil
      end

    %{attempt: attempt, transcript: transcript}
  end

  @doc """
  Everything about one run except transcript bodies (018,
  contracts/store-api.md § run_detail, FR-022, US3): settings, amendments,
  and per feature its phase attempts (execution order), escalations,
  remediation attempts, and checkpoint. Each phase attempt carries a
  `transcript_ref` (its `attempt_id`) rather than the body — retrieve one on
  demand via `transcript/1` (FR-036, SC-009).
  """
  @spec run_detail(String.t(), keyword()) ::
          {:ok, map()} | {:error, :absent} | {:error, {:damaged, term(), term()}}
  def run_detail(run_id, opts \\ []) do
    repo = served_repo(opts)
    repo_id = RepoIdentity.partition(repo)

    with {:ok, detail} <- Store.run({repo_id, run_id}) do
      {:ok, Map.put(detail, :features, Enum.map(detail.features, &feature_run_detail/1))}
    end
  end

  defp feature_run_detail(f) do
    Map.put(f, :phase_attempts, Enum.map(f.phase_attempts, &attach_transcript_ref/1))
  end

  defp attach_transcript_ref(attempt) do
    attempt |> Map.from_struct() |> Map.put(:transcript_ref, attempt.attempt_id)
  end

  @doc """
  `run_id` of `repo`'s current in-flight run, or `nil` (018,
  contracts/console-runs.md). Lets the console (`MissionControlLive`,
  `PipelineDagLive`) find the run to pass to `run_detail/1` for its cold-boot
  overlay — a fresh boot or a crash before any resume, when there is no live
  `Coordinator` to read from — without reading the store directly (FR-030c).
  """
  @spec current_run_id(String.t()) :: String.t() | nil
  def current_run_id(repo \\ Config.repo()) do
    Instance.assert_served!(repo)

    case Store.current_run_key(RepoIdentity.partition(repo)) do
      nil -> nil
      {_repo_id, run_id} -> run_id
    end
  end

  @doc """
  On-demand retrieval of one phase attempt's transcript, verbatim (018,
  FR-029). Works after the feature's worktree has been removed — the
  transcript never lived there (SC-006).
  """
  @spec transcript(tuple()) ::
          {:ok, map()} | {:error, :absent} | {:error, {:damaged, term(), term()}}
  def transcript(attempt_ref), do: Store.transcript(attempt_ref)

  @doc """
  Record the PR opened for a feature, after the fact.

  The run's own publish step records this automatically. This is the operator
  amend for when it could not: the publish failed and the PR was opened by
  hand afterwards, or the feature was built before `pr_url` was persisted at
  all. Without it the feature drawer shows "No PR recorded" forever, because
  nothing else ever writes that field.

  Defaults to the repository's current run; pass `:run_id` for an older one.
  Broadcasts the same `[:speckit, :publish, :opened]` event the live path
  emits, so an open console picks the link up immediately.

      Autonomous.record_pr("001", "https://github.com/acme/x/pull/6")
      Autonomous.record_pr("001", url, run_id: "r000001")
  """
  @spec record_pr(binary(), binary(), keyword()) :: :ok | {:error, term()}
  def record_pr(feature_id, url, opts \\ []) when is_binary(feature_id) and is_binary(url) do
    repo_id = RepoIdentity.partition(served_repo(opts))

    run_key =
      case Keyword.get(opts, :run_id) do
        nil -> Store.current_run_key(repo_id)
        run_id -> {repo_id, run_id}
      end

    case run_key do
      nil ->
        {:error, :no_run}

      run_key ->
        with :ok <- Store.record_pr_url(run_key, feature_id, url) do
          :telemetry.execute(
            [:speckit, :publish, :opened],
            %{},
            %{feature_id: feature_id, url: url}
          )

          :ok
        end
    end
  end

  @doc """
  Record a resolution against an escalation (018, FR-026). Never deletes the
  entry — the history shows both that it was raised and that it was
  resolved. Options: `:note`, `:by`.
  """
  @spec resolve_escalation(tuple(), keyword()) :: :ok | {:error, term()}
  def resolve_escalation(escalation_id, opts \\ []) do
    resolution = %{
      resolved_at: DateTime.utc_now(),
      note: Keyword.get(opts, :note),
      by: Keyword.get(opts, :by)
    }

    Store.resolve_escalation(escalation_id, resolution)
  end

  # 018: no single record to overwrite wholesale — persists the union rule's
  # two effects individually: a feature the union names but the store never
  # recorded (`:absent_from_record`) is added via `Store.Writer.add_features/2`
  # (`:pending`, same as a fresh `open_run/2` would write it), and any
  # feature genuine evidence proved `:done` that the store didn't yet record
  # as terminal is persisted the same way `Recovery.reconcile_run/2` does.
  defp maybe_write_recovered_record(run_key, proposal, opts) do
    if Keyword.get(opts, :confirm, false) do
      writer = Keyword.get(opts, :writer, Writer)
      write_absent_features(run_key, proposal, writer)
      write_recovered_corrections(run_key, proposal.report.features, writer)
      {:ok, :written, proposal}
    else
      {:ok, proposal}
    end
  end

  defp write_absent_features(run_key, proposal, writer) do
    absent_ids =
      proposal.discrepancies
      |> Enum.filter(&(&1.kind == :absent_from_record))
      |> MapSet.new(& &1.id)

    features =
      proposal.features
      |> Enum.filter(&MapSet.member?(absent_ids, &1.id))
      |> store_features()

    if features != [], do: writer.add_features(run_key, features)
  end

  defp write_recovered_corrections(run_key, feature_rows, writer) do
    Enum.each(feature_rows, fn row ->
      if row.reconciled == :done and row.recorded != :done do
        writer.record_feature_terminal(run_key, row.id, :done, :reconciled_done_signal, [])
      end
    end)
  end

  defp recovery_propose_opts(opts) do
    Keyword.take(opts, [:git, :remote, :backlog_root])
  end

  # A `Backlog.load!/1` raise (missing dir, dangling prereq, cycle) is
  # caught here rather than propagated into an operator session (Principle
  # II's boundary is `recover_record/1`, not `Backlog`, which fails loud by
  # design). No usable layout/backlog_root — nothing to load from.
  defp load_recovery_backlog(layout, opts) do
    case Keyword.get(opts, :backlog_root) || backlog_root(layout) do
      nil ->
        {:error, {:backlog, :no_backlog_root}}

      root ->
        try do
          {:ok, Backlog.load!(root)}
        rescue
          e -> {:error, {:backlog, Exception.message(e)}}
        end
    end
  end

  defp backlog_root(%Layout{breakdown_root: root}) when is_binary(root), do: root
  defp backlog_root(_layout), do: nil

  # Recovery.reconcile_run/2's `statuses` map persists a `{:resume, phase}`
  # feature as `:running` (the report's human-facing value — the feature
  # genuinely is mid-run, not never-started). The Coordinator's own
  # `Release.next_wave/4`, however, only releases `:pending` features
  # (`:running` counts as already in-flight and is never (re-)dispatched) —
  # so the *seed* fed to the Coordinator flips every `resume_phases` feature
  # to `:pending` here, letting it release normally while `dispatch_resume/7`
  # (via `resume_phases`) still starts it at the reconciled phase, not
  # `Pipeline.first()`.
  defp dispatch_statuses(statuses, resume_phases) do
    Enum.reduce(resume_phases, statuses, fn {id, _phase}, acc -> Map.put(acc, id, :pending) end)
  end

  # 026 (contracts/facade-supersession.md): a live registered worker counts
  # as an active run too — the Coordinator can be dead while its worker is
  # still writing (the exact blind spot supersession closed in `run/1`).
  # Without `:force`, a worker-only active state refuses with the same
  # `{:error, {:active_run, pid}}` shape as a live Coordinator, `pid` now
  # possibly the worker's (FR-005). With `:force`, the Coordinator is
  # stopped and the repository's workers are drained rather than bypassed
  # outright (FR-006) — `Workers.drain/1`'s own return shape is passed
  # through unchanged.
  defp guard_active_run(opts) do
    if Keyword.get(opts, :force, false) do
      # 029, contracts/facade-api.md § Resume guard: `:force` never special-
      # cases an awaiting feature — draining it is exactly what the generic
      # `Workers.drain/1` below already does (its tick loop checks
      # `Workers.drain_requested?()` first, ahead of the round row itself),
      # which lands the same `{:needs_human, :drained}` escalation the plain
      # drain fallback (T041) always produces.
      stop_previous_run()
      Workers.drain(guard_repo_id(opts))
    else
      case awaiting_feature(opts) do
        {:awaiting, feature_id} ->
          {:error, {:awaiting_answers, feature_id}}

        :none ->
          case coordinator_active_pid() do
            {:active, pid} ->
              {:error, {:active_run, pid}}

            :inactive ->
              case Workers.in_flight(guard_repo_id(opts)) do
                [%{pid: pid} | _rest] -> {:error, {:active_run, pid}}
                [] -> :ok
              end
          end
      end
    end
  end

  # 029, contracts/facade-api.md § Resume guard: checked ahead of
  # `{:active_run, pid}` so `resume/2`/`continue_run/1`/`resume_run/1` name
  # the awaiting feature specifically rather than the generic live-run
  # refusal. `:none` on any absent/damaged run — never raises.
  defp awaiting_feature(opts) do
    repo_id = guard_repo_id(opts)

    with run_key when not is_nil(run_key) <- Store.current_run_key(repo_id),
         {:ok, detail} <- Store.run(run_key),
         %{feature_id: id} <- Enum.find(detail.features, &(&1.status == :awaiting_answers)) do
      {:awaiting, id}
    else
      _ -> :none
    end
  end

  defp guard_repo_id(opts) do
    RepoIdentity.partition(served_repo(opts))
  end

  # 031 (FR-007): the one place a `:repo` option is read. In a container this
  # instance serves exactly one target, so a call naming another repository
  # raises `Instance.NotServedError` instead of touching its store. A public
  # function that gains a `:repo` option must read it through here.
  defp served_repo(opts) do
    repo = Keyword.get(opts, :repo, Config.repo())
    Instance.assert_served!(repo)
    repo
  end

  defp coordinator_active_pid do
    case Process.whereis(@coordinator) do
      nil -> :inactive
      pid -> if Coordinator.status(pid).finished?, do: :inactive, else: {:active, pid}
    end
  end

  # 018: the store's current in-flight run for the configured repo, replacing
  # `RunManifest.read/0` — a `:no_manifest`/`:corrupt_manifest` tag is kept
  # on the error for API compatibility with existing callers/tests.
  # 035: a continue reads the run it is continuing by key — it is still
  # `:parked`, so `Store.current_run_key/1` (which finds only `:in_flight`)
  # would not see it.
  defp read_resume_run(opts) do
    case Keyword.fetch(opts, :continue_parked) do
      {:ok, %{run_key: run_key}} -> read_run_by_key(run_key)
      :error -> read_current_run()
    end
  end

  defp read_run_by_key(run_key) do
    case Store.run(run_key) do
      {:ok, detail} -> {:ok, run_key, detail}
      {:error, {:damaged, _key, _reason}} -> {:error, :corrupt_manifest}
      {:error, reason} -> {:error, reason}
    end
  end

  defp read_current_run(repo \\ Config.repo()) do
    case Store.current_run_key(RepoIdentity.partition(repo)) do
      nil ->
        {:error, :no_manifest}

      run_key ->
        case Store.run(run_key) do
          {:ok, detail} -> {:ok, run_key, detail}
          {:error, {:damaged, _key, _reason}} -> {:error, :corrupt_manifest}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  # A caller-supplied :runner/:executor still wins (test seam), same
  # precedence as inject_resume_scope_strategy/12 above. 019: every resume
  # routes through the stacked executor path.
  defp inject_resume_run_strategy(opts, run_context, layout, resume_phases, run_key) do
    if Keyword.has_key?(opts, :runner) or Keyword.has_key?(opts, :executor) do
      opts
    else
      Keyword.put(
        opts,
        :executor,
        resume_run_executor(run_context, layout, resume_phases, run_key)
      )
      |> Keyword.put(:verify_target, true)
    end
  end

  # `base` (the stack's current top) is what a never-started :pending feature
  # branches from; a checkpointed feature does not re-branch — it
  # reuses/recreates its own existing worktree/branch — but still passes `base`
  # on as `:stack_base`, the reference the `:done` squash resolves its fork
  # point against. Dropping it there is what reparented a resumed feature's
  # squashed commit onto `pr_base`, flattening the stack.
  defp resume_run_executor(run_context, layout, resume_phases, run_key) do
    fn feature, base, notify ->
      Workers.spawn(run_key, feature.id, fn ->
        dispatch_resume(feature, base, notify, run_context, layout, resume_phases, run_key)
      end)

      :ok
    end
  end

  # `resume_phases` is `Recovery.reconcile_run/2`'s corrected `{:resume,
  # phase}` map (FR-004/005) — a reconciled mid-run feature resumes at the
  # phase *after* its latest committed boundary, overriding whatever the
  # checkpoint's own recorded phase would otherwise resolve to (never
  # resumes within a phase, always at a full phase boundary).
  defp dispatch_resume(feature, base, notify, run_context, layout, resume_phases, run_key) do
    case Store.checkpoint(run_key, feature.id) do
      {:ok, checkpoint} ->
        run_from_checkpoint(
          feature,
          checkpoint,
          base,
          notify,
          run_context,
          layout,
          resume_phases,
          run_key
        )

      {:error, {:damaged, _key, _reason}} ->
        notify.(feature.id, :failed, {:checkpoint, :corrupt})

      {:error, _absent_or_other} ->
        run_fresh(feature, base, notify, run_context, layout, run_key)
    end
  end

  defp run_from_checkpoint(
         feature,
         checkpoint,
         base,
         notify,
         run_context,
         layout,
         resume_phases,
         run_key
       ) do
    from_opts =
      case Map.get(resume_phases, feature.id) do
        nil -> []
        phase -> [from: phase]
      end

    case resolve_start_phase(checkpoint, from_opts, feature.workflow) do
      {:ok, start_phase} ->
        case resume_worktree(feature, layout, run_context) do
          {:ok, worktree} ->
            FeatureRunner.run(feature,
              worktree: worktree,
              ledger: Ledger,
              notify: notify,
              start_phase: start_phase,
              run_context: run_context,
              layout: layout,
              stack_base: base,
              run_key: run_key
            )

          {:error, reason} ->
            notify.(feature.id, :failed, reason)
        end

      {:error, reason} ->
        notify.(feature.id, :failed, reason)
    end
  end

  # 051: fork from what the remote holds, not a stale local ref.
  defp fresh_base(base),
    do: if(Config.refresh_base?(), do: Worktree.refresh_base(base, []), else: base)

  defp run_fresh(feature, base, notify, run_context, layout, run_key) do
    base = fresh_base(base)

    case ensure_spec_number(feature, run_key, base) do
      {:ok, feature} ->
        create_opts = if base, do: [base: base], else: []
        create_opts = create_opts ++ worktree_create_opts(layout, run_context)

        case Worktree.create(feature, create_opts) do
          {:ok, worktree} ->
            FeatureRunner.run(feature,
              worktree: worktree,
              ledger: Ledger,
              notify: notify,
              run_context: run_context,
              layout: layout,
              stack_base: base || Config.pr_base(),
              run_key: run_key
            )

          {:error, reason} ->
            notify.(feature.id, :failed, {:worktree, reason})
        end

      {:error, reason} ->
        notify.(feature.id, :failed, {:spec_number, reason})
    end
  end

  # 059: `RunContext.merge/2` plus a one-time stash of which keys the record supplied, so the
  # run's `sources` can be updated once the resume has won (see `record_resume_sources/2`). The
  # second merge of an already merged opts keeps the first stash.
  defp merge_recorded(opts, settings) do
    {merged, fell_back, taken} =
      RunContext.merge_detailed(opts, RunContext.from_map(settings))

    merged =
      if Keyword.has_key?(merged, :resume_sources),
        do: merged,
        else: Keyword.put(merged, :resume_sources, %{taken: taken, fell_back: fell_back})

    {merged, fell_back}
  end

  # Informational only: a failed write never fails the resume. Returns `{:ok, undo}`; `undo/0`
  # puts the previous `sources` back, for a continue whose start then fails (035: the re-park is
  # field-for-field).
  defp record_resume_sources(opts, run_key) do
    with %{taken: taken, fell_back: fell_back} <- Keyword.get(opts, :resume_sources),
         updates when updates != %{} <-
           SettingSource.resume_updates(taken, fell_back, RunDefaults.current()),
         {:ok, %{sources: previous}} <- Store.run(run_key),
         :ok <- Writer.record_resume_sources(run_key, updates) do
      {:ok, fn -> Writer.replace_sources(run_key, previous) end}
    else
      {:error, reason} ->
        Logger.warning(
          "could not record setting sources for #{inspect(run_key)}: #{inspect(reason)}"
        )

        {:ok, fn -> :ok end}

      _none ->
        {:ok, fn -> :ok end}
    end
  end

  defp log_context_fallback(_feature_id, []), do: :ok

  defp log_context_fallback(feature_id, fell_back) do
    Logger.info(
      "feature #{feature_id} resume: no recorded context for #{inspect(fell_back)} — " <>
        "falling back to live Config"
    )
  end

  # FR-002/003/004: an explicit/backlog feature wins over the store's
  # recorded identity whenever both exist; else the store's `feature_record`
  # slug/path rebuilds the feature; else unknown-feature. A best-effort
  # backlog load never raises past resume/2 — a missing/unloadable backlog
  # is non-fatal once store identity is available (FR-004).
  defp resolve_identity(feature_id, feature_record, opts) do
    features = resolve_features(opts)

    case Enum.find(features, &(&1.id == feature_id)) do
      nil -> checkpoint_identity(feature_id, feature_record)
      feature -> {:ok, feature}
    end
  end

  defp resolve_features(opts) do
    case Keyword.fetch(opts, :features) do
      {:ok, features} -> features
      :error -> best_effort_backlog()
    end
  end

  defp best_effort_backlog do
    load_backlog()
  rescue
    _ -> []
  end

  defp checkpoint_identity(feature_id, %{slug: slug, path: path} = record)
       when is_binary(slug) and is_binary(path) do
    {:ok,
     %Feature{
       id: feature_id,
       number: String.to_integer(feature_id),
       slug: slug,
       path: path,
       status: :pending,
       # 051: the issue link travels with the stored record so a resumed run
       # still ends its PR with `Closes #N` / `Refs #N`.
       issue: Issue.Link.from_record(Map.get(record, :issue)),
       # 070: the recorded kind; absent (pre-070) reads as spec-driven.
       workflow: Map.get(record, :workflow) || :sdd
     }}
  end

  defp checkpoint_identity(feature_id, _feature_record),
    do: {:error, {:unknown_feature, feature_id}}

  # `:from` takes precedence over the checkpoint's recorded `phase` — already
  # the correct resume-at phase either way (`FeatureRunner.checkpoint_for/3`
  # records the *next* phase for an in-progress boundary and the diverted
  # phase itself for a gate/halt/failure, so no `Pipeline.next/3` re-derivation
  # is needed here, unlike the pre-018 file checkpoint's `last_phase`).
  defp resolve_start_phase(%{phase: phase}, opts, workflow) do
    case Keyword.fetch(opts, :from) do
      {:ok, from} -> validate_phase(from, workflow)
      :error -> validate_phase(phase, workflow)
    end
  end

  defp resolve_start_phase(nil, _opts, _workflow), do: {:error, :no_checkpoint}

  # 070: only the phases of the feature's own workflow are restart points.
  defp validate_phase(phase, workflow) do
    if Pipeline.phase?(phase, workflow),
      do: {:ok, phase},
      else: {:error, {:unknown_phase, phase}}
  end

  # Reuse the kept worktree if one exists (a prior resolve/1 froze it, or the
  # feature never tore it down); else recreate it from the existing branch.
  # Never falls back to a fresh branch (FR-005, SC-005) — a missing branch is
  # a distinct worktree error, not silently re-created from HEAD. Shaped as an
  # `:executor` (feature, base, notify) so `run_stacked/4`'s stacked_runner
  # wraps it with stacking + preflight + PR-on-:done (FR-009). `base` (the
  # current stack top) does not pick a branch point here — a resumed feature
  # reuses/recreates its own existing worktree/branch, not a fresh one branched
  # off the stack — but it is still passed as `:stack_base` so the `:done`
  # squash resolves its fork point against the branch this feature actually
  # sits on rather than `pr_base`.
  defp resume_executor(
         start_phase,
         prompt,
         remediation_prompt,
         remediation_model,
         run_context,
         layout,
         start_task_phase,
         run_key
       ) do
    fn feature, base, notify ->
      Workers.spawn(run_key, feature.id, fn ->
        case resume_worktree(feature, layout, run_context) do
          {:ok, worktree} ->
            FeatureRunner.run(feature,
              worktree: worktree,
              ledger: Ledger,
              notify: notify,
              start_phase: start_phase,
              resume_prompt: prompt,
              remediation_prompt: remediation_prompt,
              remediation_model: remediation_model,
              run_context: run_context,
              layout: layout,
              start_task_phase: start_task_phase,
              reset_implement_sessions: true,
              stack_base: base || Config.pr_base(),
              run_key: run_key
            )

          {:error, reason} ->
            notify.(feature.id, :failed, reason)
        end
      end)

      :ok
    end
  end

  # Restores the located/recreated worktree before the caller re-runs the
  # interrupted phase (FR-003) — discards any uncommitted partial output a
  # crash left behind. A harmless no-op on a freshly created worktree.
  defp resume_worktree(feature, layout, run_context) do
    case ensure_spec_number(feature, current_run_key(), nil) do
      {:ok, feature} ->
        worktree = Worktree.locate(feature, worktree_create_opts(layout))

        result =
          cond do
            File.dir?(worktree.path) ->
              {:ok, worktree}

            branch_exists?(worktree.repo, worktree.branch) ->
              Worktree.create(feature, worktree_create_opts(layout, run_context))

            true ->
              {:error, :branch_missing}
          end

        case result do
          {:ok, wt} ->
            # A git failure here stays lenient.
            _ = Worktree.restore(wt)
            {:ok, wt}

          {:error, reason} ->
            {:error, {:worktree, reason}}
        end

      {:error, reason} ->
        {:error, {:spec_number, reason}}
    end
  end

  defp branch_exists?(repo, branch) do
    match?(
      {_, 0},
      System.cmd("git", ["-C", repo, "rev-parse", "--verify", "--quiet", "refs/heads/#{branch}"],
        stderr_to_stdout: true
      )
    )
  end

  # ---- internals ----------------------------------------------------------

  defp start_run(opts, extra) do
    # The per-run Coordinator is a named process that outlives a drained run, so
    # a second run/1 would collide with `{:error, {:already_started, pid}}`. Stop
    # any prior one first — re-running replaces the previous run.
    stop_previous_run()

    layout = Keyword.get(extra, :layout)

    base = [
      features: Keyword.get_lazy(opts, :features, fn -> load_backlog(layout) end),
      ledger: Ledger,
      owner: Keyword.get(opts, :owner, self()),
      name: @coordinator
    ]

    # Only forwarded when the caller (resume_run/1) supplied it — an absent key
    # preserves Coordinator.init/1's own all-:pending default (FR-006).
    base =
      case Keyword.fetch(opts, :statuses) do
        {:ok, statuses} -> Keyword.put(base, :statuses, statuses)
        :error -> base
      end

    seam(opts, :coordinator_start, &start_coordinator/1).(base ++ extra)
  end

  # Started under `CoordinatorSup`, never linked to the caller. A run's lifetime
  # is the run's: the console asks for one from inside a transient
  # `Task.Supervisor.async_nolink` process that exits as soon as the call
  # returns, and a linked Coordinator died with it — releasing the feature,
  # spawning its runner under `RunnerSup`, then vanishing. The runner kept going
  # (it is a separate child of `RunnerSup`, not linked to the Coordinator), so
  # phases ran and telemetry flowed while the console, seeing no Coordinator,
  # showed the feature's last recorded status forever.
  #
  # `:owner` still defaults to the caller — a drained run's final report goes to
  # whoever asked for it, and a caller that has since exited simply never reads
  # its mailbox.
  defp start_coordinator(args) do
    case DynamicSupervisor.start_child(
           Autonomous.CoordinatorSup,
           %{
             id: @coordinator,
             start: {Coordinator, :start_link, [args]},
             restart: :temporary,
             type: :worker
           }
         ) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:error, {:already_started, pid}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp stop_previous_run, do: stop_named(@coordinator)

  defp stop_named(name) do
    case Process.whereis(name) do
      nil -> :ok
      pid -> GenServer.stop(pid, :normal)
    end
  end

  # Beside the Coordinator, under the same supervisor, for the same reason: a
  # tracker linked to whoever asked for the run dies with them, and the
  # Coordinator — which now correctly outlives its caller — then crashes on the
  # next `set_top/2` with `no process`.
  #
  # Retires any previous run's tracker itself rather than leaving that to
  # `stop_previous_run/0`, which `start_run/2` calls *after* this — it would
  # stop the tracker this run just started.
  defp start_stack_tracker(pr_base, chain) do
    :ok = stop_named(@stack_tracker)

    DynamicSupervisor.start_child(
      Autonomous.CoordinatorSup,
      %{
        id: @stack_tracker,
        start: {StackTracker, :start_link, [pr_base, [name: @stack_tracker, chain: chain]]},
        restart: :temporary,
        type: :worker
      }
    )
  end

  defp load_backlog do
    Config.repo() |> Path.join(Config.breakdown_dir()) |> Backlog.load!()
  end

  # T013: load the selected breakdown package's own dir (per-package, not the
  # flat pre-012 dir) — the run's Layout already resolved which package via
  # resolve_scope/2. Falls back to the legacy flat Config.breakdown_dir/0 dir
  # when the resolved package dir doesn't exist (no packages were ever found
  # under specs/autonomous/breakdown/, so resolve_scope/2's placeholder scope
  # doesn't correspond to a real directory — an old-layout repo, or one that
  # hasn't adopted packages yet, FR-013) or layout has no breakdown_root
  # (`nil`/ad-hoc — unreachable in practice, an ad-hoc run always supplies
  # :features itself).
  defp load_backlog(%Layout{breakdown_root: root}) when is_binary(root) do
    if File.dir?(root), do: Backlog.load!(root), else: load_backlog()
  end

  defp load_backlog(_layout), do: load_backlog()

  # `:worktree_root` resolved from the run's `%Layout{}` (FR-003) instead of
  # `Config.worktree_root/0` — the segment-keyed machine-global root, so two
  # target repos never share a worktree subpath (SC-001).
  # 066: the harnesses the run routes to decide which integration directories must travel in.
  defp worktree_create_opts(layout, run_context),
    do: worktree_create_opts(layout) ++ [harnesses: HarnessRoute.routed(run_context)]

  defp worktree_create_opts(nil), do: []
  defp worktree_create_opts(%Layout{worktree_root: root}), do: [worktree_root: root]

  # ---- spec number allocation (022) ----------------------------------------
  #
  # Runs once per feature, before `Worktree.create/2`, in the runner task
  # (contracts/spec-number-allocation.md §3): reuse `Store.spec_number/2`
  # when a number is already recorded — no existence check, an existing
  # directory there is the expected case for a resume/retry/restart (FR-004)
  # — else allocate fresh from the base ref's `specs/` listing and record it
  # durably before any worktree exists. A run with no store (`run_key ==
  # nil`) allocates in memory only and still refuses on FR-003a.
  defp ensure_spec_number(%Feature{spec_number: n} = feature, _run_key, _base)
       when is_integer(n),
       do: {:ok, feature}

  defp ensure_spec_number(feature, run_key, base) do
    case Store.spec_number(run_key, feature.id) do
      n when is_integer(n) ->
        {:ok, %{feature | spec_number: n}}

      nil ->
        allocate_spec_number(feature, run_key, base)
    end
  end

  defp allocate_spec_number(feature, run_key, base) do
    with {:ok, entries} <- Worktree.spec_dirs(Config.repo(), base || "HEAD"),
         {:ok, n} <- SpecNumber.allocate(entries, feature.slug),
         :ok <- record_spec_number(run_key, feature.id, n) do
      {:ok, %{feature | spec_number: n}}
    end
  end

  defp record_spec_number(nil, _feature_id, _n), do: :ok

  defp record_spec_number(run_key, feature_id, n) do
    case Writer.record_spec_number(run_key, feature_id, n) do
      :ok -> :ok
      {:error, reason} -> {:error, {:not_recorded, reason}}
    end
  end

  # ---- single-spec run (specs/001-single-spec-run) -------------------------
  #
  # `run/1` already accepts an explicit `:features` list; single-spec mode
  # supplies a one-element list built by `SingleSpec` and, unless the caller
  # injected its own `:runner`/`:executor` (test seam — no real worktree to
  # seed), swaps in a seed-writing wrapper around `default_executor/4` so the
  # existing `specify` phase reads the operator's description unchanged (see
  # contracts/run_spec.md).

  # Preflight decision made BEFORE injecting our own seed_executor — injecting
  # it first would make `run_stacked/1`'s own `:runner`/`:executor` presence
  # check think the *caller* supplied a test seam and silently skip its
  # preflight for a real run. We check against the caller's original opts, run
  # the preflight ourselves when it applies, and only then inject.
  defp spec_run_opts(opts, feature, description, payloads) do
    # T023: a single-spec run is always ad-hoc scope — never a breakdown
    # package selection.
    opts = opts |> Keyword.put(:features, [feature]) |> Keyword.put(:scope, :ad_hoc)
    caller_test_mode? = Keyword.has_key?(opts, :runner) or Keyword.has_key?(opts, :executor)
    run_context = RunContext.capture(opts)

    if caller_test_mode? do
      {:ok, opts}
    else
      # 019, FR-003: the target + PR-remote preflight is unconditional now —
      # every run publishes a PR, so there is no non-PR path left to fall
      # back to.
      case verify_target_and_publish(run_context, feature.workflow) do
        :ok ->
          case preflight_layout(opts) do
            {:ok, layout} ->
              opts =
                opts
                |> Keyword.put(:layout, layout)
                |> Keyword.put(
                  :executor,
                  seed_executor(description, run_context, layout, payloads)
                )

              {:ok, opts}

            {:error, _reason} = err ->
              err
          end

        {:error, problems} ->
          {:error, {:preflight, problems}}
      end
    end
  end

  # T024: existing ad-hoc ids (dir listing under the dedicated ad-hoc location,
  # never a breakdown package's dir — packages are scope-isolated and may
  # reuse ids across each other by design, US2) + existing `feature/NNN-*`
  # branch ids (git), so an auto-assigned ad-hoc id never collides with — and
  # never clobbers — a prior ad-hoc feature. `Layout.in_repo_rel/1` accepts a
  # bare scope with no built `%Layout{}` (no segment/IO needed for this pure
  # path join).
  defp gather_taken_ids(opts) do
    repo = served_repo(opts)
    ad_hoc_dir = Keyword.get(opts, :ad_hoc_dir, Path.join(repo, Layout.in_repo_rel(:ad_hoc)))

    breakdown_ids(ad_hoc_dir) ++ branch_ids(repo)
  end

  defp breakdown_ids(dir) do
    case File.ls(dir) do
      {:ok, names} -> Enum.flat_map(names, &id_prefix/1)
      {:error, _reason} -> []
    end
  end

  defp branch_ids(repo) do
    case System.cmd("git", ["-C", repo, "branch", "--list", "feature/*"], stderr_to_stdout: true) do
      {out, 0} -> Regex.scan(~r/feature\/(\d{3,})-/, out) |> Enum.map(&Enum.at(&1, 1))
      _ -> []
    end
  end

  defp id_prefix(name) do
    case Regex.run(~r/^(\d{3,})-/, name) do
      [_, id] -> [id]
      nil -> []
    end
  end

  defp seed_executor(description, run_context, layout, payloads) do
    fn feature, base, notify ->
      Workers.spawn(current_run_key(), feature.id, fn ->
        base = fresh_base(base)

        case ensure_spec_number(feature, current_run_key(), base) do
          {:ok, feature} ->
            case Worktree.create(
                   feature,
                   [base: base] ++ worktree_create_opts(layout, run_context)
                 ) do
              {:ok, worktree} ->
                run_seeded(
                  feature,
                  worktree,
                  base,
                  {description, payloads},
                  notify,
                  run_context,
                  layout
                )

              {:error, reason} ->
                notify.(feature.id, :failed, {:worktree, reason})
            end

          {:error, reason} ->
            notify.(feature.id, :failed, {:spec_number, reason})
        end
      end)

      :ok
    end
  end

  defp run_seeded(feature, worktree, base, {description, payloads}, notify, run_context, layout) do
    # 047: the attachments are committed on the feature branch BEFORE the seed
    # (and before any session), so a retry, restore or resume finds them.
    with :ok <- commit_attachments(feature, worktree, payloads),
         :ok <- write_seed(worktree, feature, description, layout) do
      FeatureRunner.run(feature,
        worktree: worktree,
        ledger: Ledger,
        notify: notify,
        run_context: run_context,
        layout: layout,
        stack_base: base,
        run_key: current_run_key()
      )
    else
      {:attachments_failed, reason} ->
        notify.(feature.id, :failed, {:attachments, reason})

      {:error, reason} ->
        notify.(feature.id, :failed, {:seed, reason})
    end
  end

  defp commit_attachments(feature, worktree, payloads) do
    case Attachments.commit(feature, worktree, payloads) do
      :ok -> :ok
      {:error, reason} -> {:attachments_failed, reason}
    end
  end

  # Writes to <worktree>/<Layout.in_repo_rel(layout)>/<basename(feature.path)>
  # — the ad-hoc scope's worktree-relative suffix, the exact path
  # `PhaseRequest.breakdown_ref/2` resolves for the `specify` phase — and
  # ONLY inside the worktree, never the base-repo-absolute `ad_hoc_root`
  # (resolves analyze finding I1; Principle III containment, unchanged from
  # 001).
  defp write_seed(worktree, feature, description, layout) do
    path = Path.join([worktree.path, Layout.in_repo_rel(layout), Path.basename(feature.path)])

    with :ok <- File.mkdir_p(Path.dirname(path)) do
      File.write(path, seed_text(feature, description))
    end
  end

  # `{:issue, issue, notes}` (051) seeds from the captured issue; free text is
  # unchanged.
  defp seed_text(feature, {:issue, %Issue{} = issue, notes}),
    do: Issue.seed_body(feature.id, issue, notes)

  defp seed_text(feature, description), do: SingleSpec.seed_body(feature.id, description)

  # ---- stacked sequential run (019: the only run shape) -------------------
  #
  # Two injectable seams keep this testable without real worktrees or `gh`:
  #   * `:executor` — `(feature, base, notify) -> :ok`, runs one feature branched
  #     from `base` (default: worktree + `FeatureRunner` under `RunnerSup`).
  #   * `:publisher` — `(feature, base) -> {:ok, url} | {:error, term}`, pushes the
  #     branch and opens the PR (default: `publish_feature/3`, layout-closed).
  # A `:runner` override bypasses stacking entirely (used to test one-at-a-time
  # sequencing directly).

  defp run_stacked(opts, run_context, layout, run_key) do
    test_mode? = Keyword.has_key?(opts, :runner) or Keyword.has_key?(opts, :executor)

    # 039: a resume/continue injects its own `:executor` but still verifies
    # the target (`:verify_target`) — only a caller-supplied seam skips it.
    verify? = not test_mode? or Keyword.get(opts, :verify_target, false)

    with :ok <- preflight_stacked(not verify?, run_context, features_workflow(opts)),
         {:ok, marker} <- begin_continue(opts),
         {:ok, undo_sources} <- record_resume_sources(opts, run_key) do
      result = start_stacked_run(opts, marker, run_context, layout, run_key, test_mode?)
      finished = finish_stacked_run(result, marker, opts, run_key)
      with {:error, _} <- finished, do: undo_sources.()
      finished
    end
  end

  # 035: the continue's `:parked -> :in_flight` flip. Runs after every refusal
  # that can be decided without writing, and before the first process-level
  # side effect (`start_stack_tracker/2` retires the previous tracker), so an
  # attempt that loses the flip returns before it can disturb the winner.
  defp begin_continue(opts) do
    case Keyword.fetch(opts, :continue_parked) do
      :error ->
        {:ok, nil}

      {:ok, %{run_key: run_key} = marker} ->
        case Writer.continue_run(run_key) do
          :ok -> {:ok, marker}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp start_stacked_run(opts, marker, run_context, layout, run_key, test_mode?) do
    with :ok <- apply_continue_corrections(marker, opts),
         {:ok, tracker} <- start_stack_tracker(Config.pr_base(), stack_seed(opts)) do
      publisher =
        Keyword.get(opts, :publisher, fn feature, base ->
          publish_feature(feature, base, layout)
        end)

      executor =
        Keyword.get(opts, :executor, fn feature, base, notify ->
          default_executor(feature, base, notify, run_context, layout)
        end)

      merged? = Keyword.get(opts, :merged?, default_merged_fun(test_mode?))

      runner =
        Keyword.get(opts, :runner) || stacked_runner(tracker, publisher, executor, merged?)

      result =
        start_run(opts,
          context: run_context,
          layout: layout,
          run_key: run_key,
          runner: runner
        )

      with {:error, _} <- result do
        # The tracker this attempt started must not outlive its refusal.
        if marker, do: stop_named(@stack_tracker)
        result
      end
    end
  end

  defp apply_continue_corrections(%{run_key: run_key, corrections: corrections}, opts),
    do: Recovery.apply_corrections(run_key, corrections, Keyword.take(opts, [:writer]))

  defp apply_continue_corrections(_marker, _opts), do: :ok

  # Success clears any stale restore-failure annotation (a no-write when
  # already `nil`); a plain run needs nothing more. A continue that failed
  # after its flip re-parks the run (035, contracts/continue-run.md steps
  # 12-13).
  defp finish_stacked_run({:ok, _pid} = ok, _marker, _opts, run_key) do
    if run_key, do: Writer.clear_continue_restore_failure(run_key)
    ok
  end

  defp finish_stacked_run({:error, _reason} = error, nil, _opts, _run_key), do: error

  defp finish_stacked_run({:error, reason}, marker, opts, _run_key) do
    repark = seam(opts, :repark, &Writer.repark_run/2)

    case repark.(marker.run_key, Map.take(marker, [:stopped_by, :stopped_reason])) do
      :ok ->
        {:error, reason}

      {:error, restore_error} ->
        Logger.error(
          "continue_run: run #{inspect(marker.run_key)} refused (#{inspect(reason)}) " <>
            "and could not be restored to :parked (#{inspect(restore_error)}); " <>
            "it is :in_flight with nothing running — recover with resume/2"
        )

        annotate = seam(opts, :annotate, &Writer.annotate_continue_restore_failure/2)

        _ =
          annotate.(marker.run_key, %{
            refusal: inspect(reason),
            restore_error: inspect(restore_error),
            at: DateTime.utc_now()
          })

        {:error, {:continue_restore_failed, reason, restore_error}}
    end
  end

  # Test seams (`:repark`, `:annotate`, `:coordinator_start`) are honoured only
  # alongside the `:runner`/`:executor` seams.
  defp seam(opts, key, default) do
    if Keyword.has_key?(opts, :runner) or Keyword.has_key?(opts, :executor),
      do: Keyword.get(opts, key, default),
      else: default
  end

  # Where the stack already stands when this run starts.
  #
  # A fresh run starts at `pr_base` because nothing is built yet. A resume does
  # not: the features ordered before the resumed one are already `:done`, with
  # branches pushed and PRs open. Seeding at `pr_base` regardless made the
  # resumed feature's PR target `main` instead of the feature it actually
  # builds on — a chain of stacked PRs silently flattened into parallel ones
  # against the trunk, each carrying its predecessors' commits.
  #
  # The seed is therefore every backlog feature `Release.order/1` puts *before*
  # the one about to run — which is exactly what `set_top/2` would have left
  # there had this run built them itself. Absent any (a genuinely fresh run, or
  # one whose statuses were not restored), `pr_base`.
  #
  # Membership is the ordered prefix that is no longer awaiting release, not
  # the set of `:done` features, and the difference matters: reconciliation
  # renders a `:done` feature it cannot corroborate as `:blocked`
  # (`Recovery.persisted_status/1`). Selecting on `:done` dropped such a
  # feature out of the chain entirely, so `resolve_base/3` fell through to its
  # *predecessor* — the next feature branched from the wrong ref, its squash
  # anchored at the wrong fork point, and its PR re-proposed the skipped
  # feature's whole diff. Whether a link is still a legitimate base is
  # `resolve_base/3`'s question and it asks git, not the status map: a merged
  # or deleted branch is skipped there, an unmerged one is stacked on.
  defp stack_seed(opts) do
    statuses = Keyword.get(opts, :statuses) || %{}
    features = Keyword.get(opts, :features) || []

    features
    |> Release.order()
    |> Enum.filter(&(&1.group == :backlog))
    |> Enum.take_while(&(Map.get(statuses, &1.id, &1.status) not in [:pending, :running]))
    |> Enum.reverse()
    |> Enum.map(&Worktree.locate(&1).branch)
  end

  # Preflight the real target (Spec Kit scaffold + committed constitution +
  # remote) unless a seam is injected (tests supply their own
  # features/executor). `run_spec/2`'s `spec_run_opts/3` runs the same verify
  # itself before injecting its seed executor. Then the container notice
  # (contracts/run-start.md §3–§4): never an error, so it is emitted for a
  # seam-injected run too — `ContainerGuard.containerized?/0` is false under
  # the test config, so tests see it as well.
  # 070: a resumed or continued bug fix needs the bug skills again.
  defp features_workflow(opts) do
    if Enum.any?(Keyword.get(opts, :features, []), &match?(%Feature{workflow: :bugfix}, &1)),
      do: :bugfix,
      else: :sdd
  end

  defp preflight_stacked(test_mode?, run_context, workflow) do
    with :ok <- verify_target(test_mode?, run_context, workflow) do
      container_notice()
    end
  end

  defp verify_target(true, _run_context, _workflow), do: :ok

  defp verify_target(false, run_context, workflow) do
    case verify_target_and_publish(run_context, workflow) do
      :ok -> :ok
      {:error, problems} -> {:error, {:preflight, problems}}
    end
  end

  # Pack problems first, then publishing-credential problems (048, FR-008a):
  # one `{:preflight, problems}` list, all before any store write, worktree,
  # cost entry or session.
  defp verify_target_and_publish(run_context, workflow) do
    harnesses = HarnessRoute.routed(run_context)

    pack =
      TargetPreflight.verify(Config.repo(),
        check_remote: Config.pr_remote(),
        harnesses: harnesses,
        workflow: workflow,
        bugfix_harnesses:
          Map.new([:assess, :fix, :test], &{&1, HarnessRoute.resolve(&1, run_context)})
      )

    publish = PublishAuth.preflight(Config.repo(), Config.pr_remote())
    # 066 (FR-008): every routed harness must be installed and hold usable credentials.
    readiness = HarnessReadiness.check_all(harnesses)

    case {problems_of(pack), problems_of(publish), problems_of(readiness)} do
      {[], [], []} ->
        :ok

      {pack_problems, publish_problems, ready} ->
        {:error, pack_problems ++ publish_problems ++ ready}
    end
  end

  defp problems_of(:ok), do: []
  defp problems_of({:error, problems}), do: problems

  defp container_notice do
    case RuntimeNotice.container_warning(ContainerGuard.containerized?()) do
      nil -> :ok
      text -> Logger.warning(text)
    end

    :ok
  end

  # A backlog feature branches from, and targets, the newest completed branch
  # still open; on `:done` its own branch joins the chain for the next feature.
  # An ad-hoc feature always branches from `Config.pr_base()` directly, never
  # the chain, and never joins it on completion (FR-028) — one feature at a
  # time makes the tracker race-free either way.
  defp stacked_runner(tracker, publisher, executor, merged?) do
    fn feature, notify ->
      base = feature_base(feature, tracker, merged?)
      executor.(feature, base, pr_notify(feature, base, tracker, publisher, notify))
    end
  end

  defp feature_base(%Feature{group: :ad_hoc}, _tracker, _merged?), do: Config.pr_base()

  defp feature_base(%Feature{group: :backlog}, tracker, merged?),
    do: resolve_base(StackTracker.chain(tracker), StackTracker.base(tracker), merged?)

  # The newest link in the chain that is still a legitimate base, else
  # `pr_base`. A merged branch is skipped rather than stacked on: once 001 is
  # in `main`, `main <- 002` is the correct shape, and a PR targeting the
  # merged `feature/001-…` would either be closed by the forge as empty or
  # replay 001's commits. A branch deleted after its merge is skipped for the
  # same reason (`Worktree.merged?/4` treats absence as merged).
  #
  # Walks rather than checking only the newest link, so a chain merged out of
  # order still lands on something open instead of jumping to the trunk.
  defp resolve_base(chain, pr_base, merged?),
    do: Enum.find(chain, pr_base, &(not merged?.(&1)))

  # Real runs consult git. A seam-injected run has no real repository behind
  # those branch names, and `merged?/4` reads an absent branch as merged (it is
  # gone because it landed), which would collapse every seam test's chain onto
  # `pr_base` — the same reason `preflight_stacked/1` skips the real preflight.
  defp default_merged_fun(true), do: fn _branch -> false end

  defp default_merged_fun(false) do
    repo = Config.repo()
    pr_base = Config.pr_base()
    remote = Config.pr_remote()

    fn branch -> Worktree.merged?(repo, branch, pr_base, remote: remote) end
  end

  defp pr_notify(feature, base, tracker, publisher, notify) do
    fn id, status, reason ->
      if status == :done do
        handle_publish(feature, base, tracker, publisher, notify, reason)
      else
        notify.(id, status, reason)
      end
    end
  end

  # 027 US1: a backlog feature's publish failure stops the chain instead of
  # being swallowed — it converts the terminal from `:done` to `:failed` with
  # a normalized `{:publish_failed, kind, detail}` reason, skips the stack
  # push, and forwards `:failed` so the Coordinator's existing stop/park path
  # parks the run (contracts/publish-outcome.md §2). An ad-hoc feature never
  # takes this edge (FR-007, FR-028): its notification and status are
  # unaffected by a publish failure, and it never joins the chain either way.
  #
  # The opened URL is also persisted, so the console can link to the PR from a
  # `:done` feature's drawer on any later boot rather than only in the log
  # line of the session that opened it.
  defp handle_publish(feature, base, tracker, publisher, notify, reason) do
    feature = with_allocated_spec_number(feature)

    case normalize_publisher_result(publisher.(feature, base), feature, base) do
      {:ok, url} ->
        Logger.info("feature #{feature.id} PR opened: #{url}")
        record_pr_url(feature.id, url)
        maybe_clear_publish_failure(feature.id)

        :telemetry.execute(
          [:speckit, :publish, :opened],
          %{},
          %{feature_id: feature.id, url: url}
        )

        if feature.group == :backlog do
          StackTracker.push(tracker, Worktree.locate(feature).branch)
        end

        notify.(feature.id, :done, reason)

      {:error, {:publish_failed, kind, _detail} = pf} ->
        Logger.warning("feature #{feature.id} publish failed: #{PublishOutcome.describe(pf)}")

        :telemetry.execute(
          [:speckit, :publish, :failed],
          %{},
          %{feature_id: feature.id, kind: kind, reason: pf}
        )

        if feature.group == :backlog do
          record_publish_failure(feature.id, pf)
          notify.(feature.id, :failed, pf)
        else
          notify.(feature.id, :done, reason)
        end
    end
  end

  # `stacked_runner/4` closes over the pre-allocation struct: `ensure_spec_number/3`
  # allocates on a separate copy inside the executor's Task, which never flows
  # back. Without the store's number, `Worktree.locate/2` names the branch by
  # backlog number (`feature/004-…`) instead of the one the feature was built
  # on (`feature/017-…`), so the publisher checked/pushed a nonexistent branch
  # and the stack advanced onto it (mod-player r000002).
  defp with_allocated_spec_number(%Feature{spec_number: n} = feature) when is_integer(n),
    do: feature

  defp with_allocated_spec_number(feature) do
    case Store.spec_number(current_run_key(), feature.id) do
      n when is_integer(n) -> %{feature | spec_number: n}
      nil -> feature
    end
  end

  # A seam publisher (tests) may return any `{:error, term}`; normalize a
  # non-tagged term into the same `:pr_failed` shape the real `gh` failure
  # takes, so the chain-stop path and its `describe/1` rendering are uniform
  # regardless of what produced the failure.
  defp normalize_publisher_result({:ok, _url} = ok, _feature, _base), do: ok

  defp normalize_publisher_result(
         {:error, {:publish_failed, _kind, _detail}} = err,
         _feature,
         _base
       ),
       do: err

  defp normalize_publisher_result({:error, other}, feature, base) do
    branch = Worktree.locate(feature).branch

    {:error,
     {:publish_failed, :pr_failed, %{branch: branch, base: base, exit: 1, output: inspect(other)}}}
  end

  defp record_publish_failure(feature_id, pf) do
    case current_run_key() do
      nil -> :ok
      run_key -> Store.record_feature_terminal(run_key, feature_id, :failed, pf)
    end
  end

  # The publish-only continue route re-notifies `:done` for a feature whose
  # stored row is still `:failed` with the prior publish reason (`resume/2`
  # never re-runs a phase for it, so nothing else flips the status back).
  # Flips it to `:done` now that the retried publish succeeded; a no-op for
  # the ordinary first-publish path, where the row is already `:done`.
  defp maybe_clear_publish_failure(feature_id) do
    case current_run_key() do
      nil ->
        :ok

      run_key ->
        with {:ok, detail} <- Store.run(run_key),
             %{status: :failed, terminal_reason: {:publish_failed, _, _}} <-
               Enum.find(detail.features, &(&1.feature_id == feature_id)) do
          Store.record_feature_terminal(run_key, feature_id, :done, :done)
        else
          _ -> :ok
        end
    end
  end

  # Best-effort like the publish itself: a run that isn't store-backed has no
  # row to write to, and a write failure must not turn a successfully opened
  # PR into a failed run.
  defp record_pr_url(feature_id, url) do
    case current_run_key() do
      nil ->
        :ok

      run_key ->
        with {:error, reason} <- Store.record_pr_url(run_key, feature_id, url) do
          Logger.warning("feature #{feature_id} PR url not recorded: #{inspect(reason)}")
        end
    end
  end

  defp default_executor(feature, base, notify, run_context, layout) do
    Workers.spawn(current_run_key(), feature.id, fn ->
      case ensure_spec_number(feature, current_run_key(), base) do
        {:ok, feature} ->
          case Worktree.create(feature, [base: base] ++ worktree_create_opts(layout, run_context)) do
            {:ok, worktree} ->
              FeatureRunner.run(feature,
                worktree: worktree,
                ledger: Ledger,
                notify: notify,
                run_context: run_context,
                layout: layout,
                stack_base: base,
                run_key: current_run_key()
              )

            {:error, reason} ->
              notify.(feature.id, :failed, {:worktree, reason})
          end

        {:error, reason} ->
          notify.(feature.id, :failed, {:spec_number, reason})
      end
    end)

    :ok
  end

  # Real publisher: proves the branch has commits beyond its base before
  # touching git further (027 US1, contracts/publish-outcome.md §1) — an
  # unpublishable branch never reaches `push`/`gh` at all — then pushes and
  # opens a PR. A `pr_url` already recorded for this feature (the operator
  # opened it by hand via `record_pr/3`, or this is the publish-only continue
  # route retrying after a prior push already landed) short-circuits before
  # any of that.
  defp publish_feature(feature, base, layout) do
    case store_pr_url(feature.id) do
      url when is_binary(url) -> {:ok, url}
      nil -> do_publish_feature(feature, base, layout)
    end
  end

  defp do_publish_feature(feature, base, layout) do
    wt = Worktree.locate(feature, worktree_create_opts(layout))

    with {:ok, _count, _shas} <- verify_publishable(wt, base),
         :ok <- normalize_push(wt, Config.pr_remote()) do
      {title, body} = pr_text(feature, base, wt.branch)

      Config.repo()
      |> PullRequest.open(%{head: wt.branch, base: base, title: title, body: body})
      |> normalize_pr_result(wt.branch, base)
    end
  end

  defp verify_publishable(wt, base) do
    case Worktree.commits_beyond(Config.repo(), wt.branch, base) do
      {:ok, 0, %{branch_sha: branch_sha, base_sha: base_sha}} ->
        {:error,
         {:publish_failed, :empty_branch,
          %{branch: wt.branch, base: base, branch_sha: branch_sha, base_sha: base_sha}}}

      {:ok, count, shas} ->
        {:ok, count, shas}

      {:error, reason} ->
        {:error,
         {:publish_failed, :empty_branch,
          %{
            branch: wt.branch,
            base: base,
            branch_sha: "unreadable",
            base_sha: render_git_output(reason)
          }}}
    end
  end

  defp normalize_push(wt, remote) do
    case Worktree.push(wt, remote) do
      :ok ->
        :ok

      {:error, reason} ->
        {:error,
         {:publish_failed, :push_failed,
          %{branch: wt.branch, remote: remote, output: render_git_output(reason)}}}
    end
  end

  defp normalize_pr_result({:ok, url}, _branch, _base), do: {:ok, url}

  defp normalize_pr_result({:error, {:gh_failed, code, out}}, branch, base) do
    {:error,
     {:publish_failed, :pr_failed, %{branch: branch, base: base, exit: code, output: out}}}
  end

  defp render_git_output({:git_failed, _code, out}), do: out

  defp render_git_output({:remote_branch_moved, branch, moved}),
    do: "remote #{branch} moved to #{moved} since last known"

  defp render_git_output(other), do: inspect(other)

  defp store_pr_url(feature_id) do
    with run_key when run_key != nil <- current_run_key(),
         {:ok, detail} <- Store.run(run_key),
         %{pr_url: url} when is_binary(url) <-
           Enum.find(detail.features, &(&1.feature_id == feature_id)) do
      url
    else
      _ -> nil
    end
  end

  # Prefer the Claude-authored PR text `Store.Writer.record_feature_terminal/5`
  # recorded on :done (018 — replaces `Describe.read_pr/2`); fall back to a
  # template if it is absent/empty or this run isn't store-backed.
  defp pr_text(feature, base, branch) do
    PrText.build(feature, base, %{
      advanced: store_advanced_with_findings(feature.id),
      description: store_pr_description(feature.id),
      spec_label: spec_number_label(feature),
      environment_note: environment_note(feature, base, branch),
      harness_note: store_harness_note(feature.id),
      bugfix_note: bugfix_note(feature, branch)
    })
  end

  # 070: severity and attempts of a bug fix. Best-effort like the other reads: the worktree is
  # gone by now, so the assessment is read from the branch.
  defp bugfix_note(%Feature{workflow: :bugfix} = feature, branch) do
    # The publisher's struct predates spec-number allocation (see `spec_number_label/1`).
    feature =
      case Store.spec_number(current_run_key(), feature.id) do
        n when is_integer(n) -> %{feature | spec_number: n}
        _ -> feature
      end

    attempt = store_bugfix_attempt(feature.id)

    BugfixNote.pr_note(%{
      feature: feature,
      attempt: attempt,
      limit: max(attempt, Bugfix.default_max_attempts()),
      severity: branch_severity(feature, attempt, branch),
      outcomes: store_bugfix_outcomes(feature.id),
      verify_after_merge: store_verify_after_merge(feature.id)
    })
  end

  defp bugfix_note(_feature, _branch), do: ""

  # 072: why each earlier attempt ended, from the run record (empty when none is recorded).
  defp store_bugfix_outcomes(feature_id) do
    with run_key when run_key != nil <- current_run_key(),
         {:ok, detail} <- Store.run(run_key),
         %{bugfix_outcomes: [_ | _] = outcomes} <-
           Enum.find(detail.features, &(&1.feature_id == feature_id)) do
      outcomes
    else
      _ -> []
    end
  end

  # 072: the checks a verify-after-merge `done` accepted, from the run record (`nil` when none).
  defp store_verify_after_merge(feature_id) do
    with run_key when run_key != nil <- current_run_key(),
         {:ok, detail} <- Store.run(run_key),
         %{verify_after_merge: %{} = annotation} <-
           Enum.find(detail.features, &(&1.feature_id == feature_id)) do
      annotation
    else
      _ -> nil
    end
  end

  defp store_bugfix_attempt(feature_id) do
    with run_key when run_key != nil <- current_run_key(),
         {:ok, detail} <- Store.run(run_key),
         %{phase_attempts: attempts} <-
           Enum.find(detail.features, &(&1.feature_id == feature_id)),
         [_ | _] = numbers <- for(%{bugfix_attempt: n} <- attempts, is_integer(n), do: n) do
      Enum.max(numbers)
    else
      _ -> 1
    end
  end

  defp branch_severity(feature, attempt, branch) do
    spec = "#{branch}:#{BugDir.file(feature, attempt, :assessment)}"

    with {text, 0} <-
           System.cmd("git", ["-C", Config.repo(), "show", spec], stderr_to_stdout: true),
         {:ok, %{severity: severity}} <- BugReport.parse_assessment(text) do
      severity
    else
      _ -> nil
    end
  end

  # 066 (FR-010): which harness ran each phase, only when one other than the default did.
  # Best-effort like the other store reads: a read failure or a store-less run yields no note.
  defp store_harness_note(feature_id) do
    with run_key when run_key != nil <- current_run_key(),
         {:ok, detail} <- Store.run(run_key),
         %{phase_attempts: attempts} <-
           Enum.find(detail.features, &(&1.feature_id == feature_id)) do
      Autonomous.HarnessNote.pr_note(attempts)
    else
      _ -> ""
    end
  end

  # Feature 063 (FR-014): says when an environment change takes effect. Reads only git's
  # diff of the PR's own commits and the declared data — never a worktree file. A git
  # failure warns and yields no note.
  defp environment_note(feature, base, branch) do
    changed =
      case Worktree.changed_paths(Config.repo(), branch, base) do
        {:ok, paths} ->
          paths

        {:error, reason} ->
          Logger.warning("feature #{feature.id} environment note skipped: #{inspect(reason)}")

          []
      end

    EnvironmentChange.pr_note(changed, DeclaredEnvironment.current())
  end

  # Read from the store, not `feature.spec_number` — the closure `publish_feature/3`
  # runs from (`stacked_runner/4`'s `feature` var) is the pre-allocation
  # struct; allocation happens on a separate copy inside the executor's Task
  # and never flows back here. Machine value, real field name, "not
  # allocated" when nil (Constitution Principle VII).
  defp spec_number_label(feature) do
    case Store.spec_number(current_run_key(), feature.id) do
      n when is_integer(n) -> String.pad_leading(Integer.to_string(n), 3, "0")
      nil -> "not allocated"
    end
  end

  defp store_pr_description(feature_id) do
    with run_key when run_key != nil <- current_run_key(),
         {:ok, detail} <- Store.run(run_key),
         %{pr_description: %{} = pr} <-
           Enum.find(detail.features, &(&1.feature_id == feature_id)) do
      pr
    else
      _ -> nil
    end
  end

  # Feature 021, contracts/advanced-record.md §5.3: best-effort like
  # `store_pr_description/1` — a non-store-backed run or a read failure
  # yields `nil`, and `Remediation.pr_note/1` renders that as `""`, so a PR
  # still opens.
  defp store_advanced_with_findings(feature_id) do
    with run_key when run_key != nil <- current_run_key(),
         {:ok, detail} <- Store.run(run_key),
         %{advanced_with_findings: %{} = record} <-
           Enum.find(detail.features, &(&1.feature_id == feature_id)) do
      record
    else
      _ -> nil
    end
  end

  # The store's `{repo_id, run_id}` for `repo`'s current in-flight run, or
  # `nil` (018) — the lookup a closure built *before* the run's `run_key` is
  # known (`run_spec/2`'s seed closures) or reused across a resume (which
  # continues rather than re-opens) resolves at call time instead of having
  # a freshly-minted run_id threaded through it.
  defp current_run_key(repo \\ Config.repo()) do
    Store.current_run_key(RepoIdentity.partition(repo))
  end
end
