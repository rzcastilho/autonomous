defmodule Autonomous.Config do
  @moduledoc """
  Typed accessors over `config :autonomous` (see `config/config.exs`).

  All reads go through `Application.get_env/3` so tests can override values with
  `Application.put_env/3`. Model values are the routed harness's own names (for Claude
  Code the CLI aliases `opus`/`sonnet`, not full model strings); defaults come from the
  harness descriptions (feature 066) and reproducibility from each harness's
  `models.resolve_env` variables.
  """

  alias Autonomous.{HarnessCatalog, HarnessDescription}

  @app :autonomous

  # The routed phases `models/0` reports (feature 065 routing; `init` is outside on purpose:
  # `models/0` feeds RunDefaults, LiveConfig and every recorded run setting, none of which may
  # gain an `init` entry). Defaults live in the harness descriptions (066), not here.
  @routed_phases ~w(specify clarify plan tasks analyze implement converge describe
                   assess review fix test)a

  @default_init_cost_estimate 0.60

  @doc "Path to the target Spec Kit repo the orchestrator drives."
  @spec repo() :: String.t()
  def repo, do: get(:repo, ".")

  @doc """
  **Legacy (pre-012).** Directory holding `NNN-*.md` breakdown files, relative
  to `repo/0` — the flat, single-package layout `Layout`/`specs_root/0`
  superseded (`specs/autonomous/breakdown/<slug>`, FR-005/FR-007). No new
  write path resolves through this function; it survives only as the
  `layout: nil` fallback in `PhaseRequest`, the facade's own placeholder/
  legacy-package-detection scope, `SingleSpec`, and the read-only LiveViews —
  every one of them a backward-compatibility path for a repo that hasn't
  adopted `specs/autonomous/breakdown/` yet (FR-013).
  """
  @spec breakdown_dir() :: String.t()
  def breakdown_dir, do: get(:breakdown_dir, "docs/breakdown")

  @doc """
  **Legacy (pre-012).** Root under which per-feature git worktrees are
  created — the sibling-of-repo default `Layout.worktree_root` (machine-global,
  keyed by repository identity, FR-003) superseded. No new write path resolves
  through this function; `Worktree.create/2`'s `layout: nil` (test/legacy)
  fallback is its only remaining caller.
  """
  @spec worktree_root() :: String.t()
  def worktree_root, do: get(:worktree_root, "../.speckit-worktrees")

  @doc """
  Machine-global base for worktrees + durable transcripts, keyed by repository
  identity (`RepoIdentity.segment/1`). Default `~/.autonomous`, expanded at read
  time; overridable via `Application.put_env/3` (tests point it at a tmp dir).
  """
  @spec autonomous_root() :: String.t()
  def autonomous_root, do: get(:autonomous_root, "~/.autonomous") |> Path.expand()

  @doc """
  In-repo root for committed breakdown/ad-hoc feature files, relative to
  `repo/0`. Default `specs/autonomous`.
  """
  @spec specs_root() :: String.t()
  def specs_root, do: get(:specs_root, "specs/autonomous")

  @doc """
  The explicitly chosen models (`config :autonomous, :models`): what a run option, a live edit or
  `[run.models]` set. Defaults are not in it — they belong to the harness each phase routes to
  (`HarnessDescription.models.defaults`, feature 066), so a default of one harness can never
  reach another.
  """
  @spec explicit_models() :: %{atom() => String.t()}
  def explicit_models, do: get(:models, %{})

  @doc """
  Per-phase model map for a run on the default harness: the explicit choice, else that
  harness's default, for each routed phase. (`init` is not part of it.)
  """
  @spec models() :: %{atom() => String.t()}
  def models do
    Map.new(@routed_phases, fn phase -> {phase, model_for(phase)} end)
    |> Map.merge(Map.drop(explicit_models(), [:init]))
  end

  @doc """
  Model for a phase or session key on `harness` (default: the built-in default harness): the
  explicit choice, else that harness's default for `phase`. Raises if there is neither — a
  missing route is a config bug, not a silent fallback.
  """
  @spec model_for(atom(), String.t() | nil) :: String.t()
  def model_for(phase, harness \\ nil) when is_atom(phase) do
    case Map.fetch(explicit_models(), phase) do
      {:ok, model} ->
        model

      :error ->
        default_model(harness || HarnessCatalog.default_name(), phase) ||
          raise ArgumentError,
                "no model configured for phase #{inspect(phase)}; " <>
                  "known phases: #{inspect(@routed_phases ++ [:init])}"
    end
  end

  @doc "The default model of `harness` for `phase` (a `models.defaults` key), or `nil`."
  @spec default_model(String.t(), atom()) :: String.t() | nil
  def default_model(harness, phase),
    do:
      harness
      |> HarnessCatalog.fetch!()
      |> Map.fetch!(:models)
      |> Map.fetch!(:defaults)
      |> Map.get(phase)

  @doc "The model names `harness` (default: the built-in default) accepts by list."
  @spec valid_models(String.t() | nil) :: [String.t()]
  def valid_models(harness \\ nil),
    do: HarnessCatalog.fetch!(harness || HarnessCatalog.default_name()).models.accepted

  @doc """
  Resolve the model for a pre-phase remediation step: an explicit `override` wins when the
  harness accepts it; `nil` defaults to `model_for(target_phase)` (FR-011). An unacceptable
  override is rejected loudly rather than silently defaulted (Principle II).
  """
  @spec remediation_model(atom(), String.t() | nil, String.t() | nil) ::
          {:ok, String.t()} | {:error, {:unknown_model, String.t()}}
  def remediation_model(target_phase, override, harness \\ nil)

  def remediation_model(target_phase, nil, harness) when is_atom(target_phase),
    do: {:ok, model_for(target_phase, harness)}

  def remediation_model(_target_phase, override, harness) do
    d = HarnessCatalog.fetch!(harness || HarnessCatalog.default_name())

    if HarnessDescription.accepts_model?(d, override),
      do: {:ok, override},
      else: {:error, {:unknown_model, override}}
  end

  @doc "Ordered plan stack passed to the plan phase."
  @spec plan_stack() :: [String.t()]
  def plan_stack, do: get(:plan_stack, [])

  @doc "Root base branch for the first feature's PR in the stacked workflow."
  @spec pr_base() :: String.t()
  def pr_base, do: get(:pr_base, "main")

  @doc "Whether a fresh feature forks from the freshly fetched remote base (051)."
  @spec refresh_base?() :: boolean()
  def refresh_base?, do: get(:refresh_base, true)

  @doc "Upper bound (ms) on the fetch behind `Worktree.refresh_base/2`."
  @spec refresh_base_timeout_ms() :: pos_integer()
  def refresh_base_timeout_ms, do: get(:refresh_base_timeout_ms, 30_000)

  @doc "Git remote to push feature branches to (and preflight) in the PR workflow."
  @spec pr_remote() :: String.t()
  def pr_remote, do: get(:pr_remote, "origin")

  @doc """
  Wall-clock deadline (ms) for one harness session — a whole phase, or one
  implement chunk — enforced inside the action by `PhaseSession`. The outer
  `AgentServer.call` timeout is always derived from it
  (`PhaseSession.call_timeout/1`), so the deadline is the governing guard and
  the call can never fire first.
  """
  @spec phase_timeout() :: pos_integer()
  def phase_timeout, do: get(:phase_timeout, :timer.minutes(50))

  @doc """
  Module implementing `Autonomous.ContainerEngine.Cli` — the `docker` boundary used
  to probe the engine sidecar and clean it up at phase boundaries (feature 046).
  Tests inject a stub.
  """
  @spec container_engine_cli() :: module()
  def container_engine_cli, do: get(:container_engine_cli, Autonomous.ContainerEngine.Cli)

  @doc """
  Hard bound, in ms, on one end-of-phase engine cleanup (feature 046). Cleanup is
  not a session, so it is deliberately outside the session deadline.
  """
  @spec container_engine_cleanup_timeout_ms() :: pos_integer()
  def container_engine_cleanup_timeout_ms, do: get(:container_engine_cleanup_timeout_ms, 120_000)

  @doc "Maximum attachments on one single-spec run (feature 047)."
  @spec attachment_max_files() :: pos_integer()
  def attachment_max_files, do: positive!(:attachment_max_files, 10)

  @doc """
  Maximum size in bytes of one attachment (feature 047). Default 6 MB; a configured
  value above what a `Read` can return within the ACP frame limit is clamped to
  `Attachments.Limits.max_file_bytes(acp_frame_bytes())` (feature 065, FR-014): a base64
  line past the frame limit ends the session silently.
  """
  @spec attachment_max_file_bytes() :: pos_integer()
  def attachment_max_file_bytes,
    do:
      min(
        positive!(:attachment_max_file_bytes, 6_000_000),
        Autonomous.Attachments.Limits.max_file_bytes(acp_frame_bytes())
      )

  @doc "Maximum combined size in bytes of one run's attachments (feature 047)."
  @spec attachment_max_total_bytes() :: pos_integer()
  def attachment_max_total_bytes, do: positive!(:attachment_max_total_bytes, 25_000_000)

  @doc "Maximum bytes of a GitHub issue body copied into a single-spec seed (feature 051)."
  @spec issue_body_max_bytes() :: pos_integer()
  def issue_body_max_bytes, do: positive!(:issue_body_max_bytes, 65_536)

  @doc "Bound, in ms, on one GitHub issue / PR-state read through `gh` (feature 051)."
  @spec issue_read_timeout_ms() :: pos_integer()
  def issue_read_timeout_ms, do: positive!(:issue_read_timeout_ms, 15_000)

  @doc """
  Largest ACP frame, in bytes, the harness accepts (feature 065, FR-014): a frame past
  it ends the session. Read from `config :jido_harness, :acp_max_frame_bytes`
  (default 16 MiB). The attachment per-file maximum derives from it
  (`Autonomous.Attachments.Limits.max_file_bytes/1`).
  """
  @spec acp_frame_bytes() :: pos_integer()
  def acp_frame_bytes do
    case Application.get_env(:jido_harness, :acp_max_frame_bytes, 16_777_216) do
      n when is_integer(n) and n > 0 ->
        n

      other ->
        raise ArgumentError,
              "acp_max_frame_bytes must be a positive integer, got: #{inspect(other)}"
    end
  end

  @doc "Stderr lines kept from the start of a session's conversation record (feature 043)."
  @spec conversation_stderr_head() :: pos_integer()
  def conversation_stderr_head, do: positive!(:conversation_stderr_head, 1000)

  @doc "Stderr lines kept from the end of a session's conversation record (feature 043)."
  @spec conversation_stderr_tail() :: pos_integer()
  def conversation_stderr_tail, do: positive!(:conversation_stderr_tail, 1000)

  @doc """
  Per-task deadline extension (ms) for an implement chunk — see
  `Chunking.deadline_ms/2`: `max(phase_timeout(), per_task * task_count)`.
  """
  @spec implement_chunk_timeout_per_task() :: pos_integer()
  def implement_chunk_timeout_per_task,
    do: get(:implement_chunk_timeout_per_task, :timer.minutes(4))

  @doc """
  How many times to retry a phase that fails **transiently** (a server/API drop —
  see `PhaseResult.transient?/1`) before failing the feature. A real,
  deterministic failure is never retried.
  """
  @spec phase_max_retries() :: non_neg_integer()
  def phase_max_retries, do: get(:phase_max_retries, 1)

  @doc """
  Consecutive no-progress attempts on one task-phase before it is judged stuck
  (FR-013). Progress resets this counter; it is distinct from the session
  ceiling (`implement_sessions_per_task_phase/0` + `implement_sessions_headroom/0`).
  """
  @spec implement_no_progress_limit() :: pos_integer()
  def implement_no_progress_limit, do: get(:implement_no_progress_limit, 3)

  @doc """
  Session-ceiling formula multiplier (FR-013a): the ceiling is
  `implement_sessions_per_task_phase() * task_phase_count + implement_sessions_headroom()`,
  frozen once at implement-step start (research R8).
  """
  @spec implement_sessions_per_task_phase() :: pos_integer()
  def implement_sessions_per_task_phase, do: get(:implement_sessions_per_task_phase, 2)

  @doc "Session-ceiling formula constant (FR-013a) — see `implement_sessions_per_task_phase/0`."
  @spec implement_sessions_headroom() :: non_neg_integer()
  def implement_sessions_headroom, do: get(:implement_sessions_headroom, 4)

  @doc "Pinned Spec Kit CLI tag (drift diagnosis)."
  @spec speckit_version() :: String.t()
  def speckit_version, do: get(:speckit_version, "v1.4.2")

  @doc "Default: whether the analyze auto-remediation loop runs at all (FR-002/FR-010)."
  @spec auto_remediation?() :: boolean()
  def auto_remediation?, do: get(:auto_remediation, true)

  @doc "Default severity threshold (inclusive floor) that triggers a remediation attempt."
  @spec auto_remediation_threshold() :: atom()
  def auto_remediation_threshold, do: get(:auto_remediation_threshold, :high)

  @doc "Default per-run attempt limit (1..5) for the auto-remediation loop."
  @spec auto_remediation_attempt_limit() :: pos_integer()
  def auto_remediation_attempt_limit, do: get(:auto_remediation_attempt_limit, 2)

  @doc """
  The bugfix attempt limit declared as `run.bugfix.max_attempts` (070); `nil` when the target
  declares none (`Bugfix.default_max_attempts/0` then applies).
  """
  @spec bugfix_max_attempts() :: pos_integer() | nil
  def bugfix_max_attempts, do: get(:bugfix_max_attempts, nil)

  @doc """
  The re-fix bound declared as `run.bugfix.max_refixes` (072); `nil` when the target declares
  none (`Bugfix.default_max_refixes/0` then applies).
  """
  @spec bugfix_max_refixes() :: non_neg_integer() | nil
  def bugfix_max_refixes, do: get(:bugfix_max_refixes, nil)

  @doc """
  Whether the target declared `run.bugfix.accept_deferred` (072); `nil` when it declares none
  (off by default).
  """
  @spec bugfix_accept_deferred() :: boolean() | nil
  def bugfix_accept_deferred, do: get(:bugfix_accept_deferred, nil)

  @doc "The `run.harness.default` declared in the target file (`nil` = none; 066)."
  @spec harness_default() :: String.t() | nil
  def harness_default, do: get(:harness_default, nil)

  @doc "The per-key routes (`run.harness.<key>`, string keys) declared in the target file, or `nil` (066)."
  @spec harness_routes() :: %{String.t() => String.t()} | nil
  def harness_routes, do: get(:harness_routes, nil)

  @doc "Default model alias override for the auto-remediation step (`nil` = analyze's model)."
  @spec auto_remediation_model() :: String.t() | nil
  def auto_remediation_model, do: get(:auto_remediation_model, nil)

  @doc "The default exhaustion policy for a run that does not choose one (feature 021, FR-002)."
  @spec auto_remediation_exhaustion_policy() :: :escalate | :proceed
  def auto_remediation_exhaustion_policy,
    do: get(:auto_remediation_exhaustion_policy, :escalate)

  @default_cost_estimates %{
    specify: 0.20,
    clarify: 0.40,
    plan: 0.60,
    tasks: 0.30,
    analyze: 0.40,
    implement: 2.50,
    converge: 0.30,
    remediation: 0.30,
    assess: 0.40,
    review: 0.40,
    fix: 0.60,
    test: 0.30
  }

  @price_classes [:input, :output, :cache_read, :cache_write]

  @doc """
  The full model id behind a routed model value (065, per harness since 066). An alias the
  harness lists as resolvable goes through its `resolve_env` template, read at call time; `nil`
  when that variable is unset or blank (the CLI then picks the model, so no id is known). Any
  other string is taken as already a full id.
  """
  @spec model_id(String.t() | nil, String.t() | nil) :: String.t() | nil
  def model_id(model, harness \\ nil),
    do: HarnessCatalog.model_id(harness || HarnessCatalog.default_name(), model)

  @doc """
  The configured price (`%{input:, output:, cache_read:, cache_write:}`, USD per million
  tokens) for `model` (alias or full id), or `nil` when the model has no price or the price
  lacks a class — a partial price never yields a partial figure (`Cost`).
  """
  @spec model_price(String.t() | nil, String.t() | nil) :: %{atom() => number()} | nil
  def model_price(model, harness \\ nil) do
    with id when is_binary(id) <- model_id(model, harness),
         %{} = price <- get(:model_prices, %{}) |> Map.get(id),
         true <- Enum.all?(@price_classes, &is_number(Map.get(price, &1))) do
      Map.take(price, @price_classes)
    else
      _ -> nil
    end
  end

  @doc "Fallback per-phase USD cost estimate (used when the run surfaces no cost)."
  @spec cost_estimate(atom()) :: number()
  def cost_estimate(:init) do
    get(:cost_estimates, @default_cost_estimates) |> Map.get(:init, @default_init_cost_estimate)
  end

  def cost_estimate(phase) when is_atom(phase) do
    get(:cost_estimates, @default_cost_estimates) |> Map.get(phase, 0.0)
  end

  @doc """
  Directory the Mnesia store lives under (018). Default
  `<autonomous_root/0>/mnesia`, expanded at read time; never inside a target
  repository tree (FR-005).

  In the container (031) `AUTONOMOUS_STORE_DIR` — exported from the
  `Autonomous.Instance` derivation — sets it to
  `<state_root>/instances/<segment>/mnesia`, one store per target. The default
  path is unchanged for host/test.
  """
  @spec store_dir() :: String.t()
  def store_dir, do: get(:store_dir, Path.join(autonomous_root(), "mnesia")) |> Path.expand()

  @doc """
  Store capacity ceiling in bytes (018, FR-031b), kept safely under the DETS
  per-table ceiling `disc_only_copies` inherits. Default 1.5 GB.
  """
  @spec store_capacity_bytes() :: pos_integer()
  def store_capacity_bytes, do: get(:store_capacity_bytes, 1_500_000_000)

  @doc """
  Headroom (018, FR-031b) reserved below `store_capacity_bytes/0` — a run is
  refused once `used + headroom > capacity`. Default 150 MB (10%).
  """
  @spec store_headroom_bytes() :: pos_integer()
  def store_headroom_bytes, do: get(:store_headroom_bytes, 150_000_000)

  @doc "Default: whether interactive clarify answering is on for a run (029, FR-001)."
  @spec interactive_clarify?() :: boolean()
  def interactive_clarify?, do: get(:interactive_clarify, false)

  @doc "Default seconds an operator has to answer before a round times out (029, 60..86_400)."
  @spec clarify_answer_timeout_s() :: pos_integer()
  def clarify_answer_timeout_s, do: get(:clarify_answer_timeout_s, 1_800)

  @doc "Default max interactive-clarify rounds per feature run (029, 1..5)."
  @spec clarify_max_rounds() :: pos_integer()
  def clarify_max_rounds, do: get(:clarify_max_rounds, 3)

  @doc "Wait-loop poll interval in ms while a feature is `:awaiting_answers` (029). Not a run setting."
  @spec clarify_poll_ms() :: pos_integer()
  def clarify_poll_ms, do: get(:clarify_poll_ms, 1_000)

  @spec get(atom(), term()) :: term()
  defp positive!(key, default) do
    case get(key, default) do
      n when is_integer(n) and n > 0 ->
        n

      other ->
        raise ArgumentError,
              "config :#{@app}, #{inspect(key)} must be a positive integer, got: #{inspect(other)}"
    end
  end

  defp get(key, default), do: Application.get_env(@app, key, default)
end
