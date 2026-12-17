import Config

# 031: the orchestrator boots only inside its container image
# (AUTONOMOUS_CONTAINER=1). The :test block below is the one override, so
# `mix test` runs on the host and in the image alike (FR-004).
config :autonomous, require_container: true

# Keep test output readable — the runner logs a line per phase transition.
if config_env() == :test do
  config :logger, level: :warning

  # Durable transcripts default to a repo-relative sibling dir; in tests pin them
  # to a tmp path so runs that drive FeatureRunner/Transcripts don't write into
  # the real ../.speckit-transcripts. `autonomous_root` (012) is the
  # machine-global base for the new Layout-resolved worktree/transcript roots —
  # pin it too, or every facade-preflight test would create real dirs under the
  # developer's actual `~/.autonomous`.
  config :autonomous,
    require_container: false,
    transcript_root: Path.join(System.tmp_dir!(), "speckit_test_transcripts"),
    autonomous_root: Path.join(System.tmp_dir!(), "speckit_test_autonomous"),
    # 048: the publishing preflight probes the developer's own agent and gh login;
    # pin a fully credentialed answer so facade tests never depend on the host.
    # Tests of the refusal override it.
    publish_facts: %{agent: {:keys, 1}, token?: false, login: :present, remote_scheme: :other}
end

# ---------------------------------------------------------------------------
# Control-plane console (008) — Phoenix LiveView on Bandit, loopback bind, no
# auth pipeline (FR-035). `mix phx.server` is the only thing that actually
# opens the TCP listener (it sets Application.put_env(:phoenix, :serve_endpoints,
# true)); plain `mix test`/`iex -S mix` boot the endpoint's config process
# without binding a port, so the console never competes for 4000 during the
# hermetic test suite.
# ---------------------------------------------------------------------------
config :autonomous, Autonomous.Web.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  url: [host: "localhost"],
  http: [ip: {127, 0, 0, 1}, port: 4000],
  secret_key_base: "d95b33a1423f921b332c4b90b63972ea850e12e0a70ad8a467c73d6b59453320d95b33a",
  live_view: [signing_salt: "sO2z3sYqCPqm9k1r"],
  pubsub_server: Autonomous.PubSub,
  render_errors: [formats: [html: Autonomous.Web.ErrorHTML], layout: false],
  # quickstart.md tells the operator to open http://127.0.0.1:<port>/, but
  # `url: [host: "localhost"]` alone makes Phoenix's default check_origin
  # reject the LiveView socket's Origin header on that host — the page loads
  # (dead render) but every phx-click/phx-submit is silently inert (no error
  # banner). Both loopback spellings are the same trusted single-operator
  # console (FR-035), so both are allowed explicitly.
  check_origin: ["http://localhost:4000", "http://127.0.0.1:4000"]

config :phoenix, :json_library, Jason

# ---------------------------------------------------------------------------
# jido_harness v3 provider registration (065)
#
# v3 carries its providers (:claude included, over ACP); no adapter is registered here.
# ---------------------------------------------------------------------------
config :jido_harness,
  default_provider: :claude,
  # 065: ACP frame limit (default 1 MiB must not apply: a 6 MB attachment is read into a
  # frame). Attachment limits derive from it (Autonomous.Attachments.Limits). The turn and
  # session timeouts stay unset: the session deadline lives in Autonomous.PhaseSession.
  acp_max_frame_bytes: 16_777_216

# 065: process-group teardown graces (SIGINT -> SIGTERM -> SIGKILL), well inside the 15 s bound.
# `memory_bytes` is the agent process's output retention (default 1 MiB): a frame larger than
# it is dropped as a replay gap and ends the session (`output_gap`), so it must hold at least
# two frames of the size above (found by `harness_frame_limit_test`).
config :jido_harness,
  process_manager: %{cancel_grace_ms: 3_000, term_grace_ms: 3_000, memory_bytes: 33_554_432}

# jido_action execution guards — BOTH deliberately disabled.
#
# The phase deadline lives in `Autonomous.PhaseSession`, inside the
# action, where it can be sized per scope (a 23-task implement chunk is not a
# 6-task one) and where it can shut the CLI subprocess down cleanly. jido_action's
# own guards fight that:
#
#   * `default_timeout` (was 45 min) killed the action's Task from outside,
#     which orphaned the `claude` OS process — the SDK transport is linked, not
#     exit-trapping, so its `terminate/2` (the thing that kills the subprocess)
#     never ran. Observed live on mod-player 003: a CLI kept editing the
#     worktree for an hour after the phase was marked failed.
#   * `default_max_retries` (was jido_action's default, 1) treats that
#     `TimeoutError` as retryable and silently re-ran the WHOLE phase — a second
#     CLI session in the same worktree — and, when the retry failed too,
#     `AgentServer.call` still returned `{:ok, agent}` with the previous phase's
#     state in place. Transient retries are an orchestrator decision
#     (`phase_max_retries`, `PhaseStep`), never a library default.
#
# `default_timeout: 0` runs the action inline (no extra Task); the outer
# `AgentServer.call` timeout — always deadline + grace, see
# `PhaseSession.call_timeout/1` — remains the last-resort guard.
# ---------------------------------------------------------------------------
config :jido_action, default_timeout: 0, default_max_retries: 0

# ---------------------------------------------------------------------------
# autonomous — orchestrator configuration (consumed via Autonomous.Config).
# Model values are CLI ALIASES (opus/sonnet), not full model strings — the
# harness accepts the aliases (docs/harness-contract.md Q3); pin reproducibility with
# the ANTHROPIC_DEFAULT_{OPUS,SONNET}_MODEL env vars (see :models below).
# ---------------------------------------------------------------------------
config :autonomous,
  # Path to the repo the orchestrator drives (the target Spec Kit repo).
  # scripts/autonomous sets it from --target via AUTONOMOUS_REPO.
  repo: ".",
  # 066: EXTRA directories of harness description files (`*.json`), read after the shipped
  # `priv/harnesses/`. Empty outside tests (config/config.exs test block adds
  # `test/support/harnesses`); the Python reader takes `AUTONOMOUS_HARNESS_DIRS`.
  harness_dirs: [],
  # LEGACY (pre-012): flat breakdown dir, relative to :repo. New runs read
  # `specs/autonomous/breakdown/<package>/` (:specs_root); this survives only
  # as the layout-less fallback (see Config.breakdown_dir/0).
  breakdown_dir: "docs/breakdown",
  # LEGACY (pre-012): sibling worktree root. Live runs use the Layout under
  # :autonomous_root (~/.autonomous/worktrees/<segment>/).
  worktree_root: "../.speckit-worktrees",
  # Per-phase model routing (066): the DEFAULT models are data in the harness descriptions
  # (`priv/harnesses/<name>.json`, `models.defaults`); `:models` holds only explicit choices
  # (a run option, a live edit, `[run.models]` in `.autonomous.toml`) and is unset by default.
  # Values are the harness's own model names (Claude Code: the aliases opus/sonnet, which
  # the v3 harness accepts — docs/harness-contract.md Q3). For reproducibility, pin a
  # harness's alias -> full-model mapping through its `models.resolve_env` variable
  # (Claude Code: ANTHROPIC_DEFAULT_{OPUS,SONNET,HAIKU}_MODEL), not by putting full strings
  # here. See docs/harness-contract.md.
  # Ordered plan stack passed to the plan phase. EMPTY BY DEFAULT: plan then
  # derives the stack from the target's own constitution and manifest
  # (mix.exs/package.json/…). Set it only for a target that genuinely cannot be
  # derived — e.g. the LedgerLite spec deliberately delegates language/format to
  # plan, so that target declares run.plan_stack = ["Python 3 (standard library only:
  # argparse, unittest; no third-party dependencies)"] in .autonomous.toml.
  #
  # A stack that contradicts the target (the old hardcoded Python default against
  # an Elixir/Phoenix target) makes plan REFUSE and ask which to use — an
  # unanswerable question in a headless run, so plan writes no plan.md and every
  # later phase silently no-ops. See [run] in .autonomous.toml (059).
  plan_stack: [],
  # Root base branch for the first feature's PR; later features stack on the prior.
  pr_base: "main",
  # Remote to push feature branches to (and preflight) in the PR workflow.
  pr_remote: "origin",
  # 051: refresh the base from `pr_remote` before a fresh feature forks from it,
  # bounded by this many ms (a fetch that cannot finish never blocks a run).
  refresh_base: true,
  refresh_base_timeout_ms: 30_000,
  # Wall-clock deadline for one harness session (a phase, or one implement
  # chunk), enforced inside the action by `PhaseSession` — on expiry the CLI
  # subprocess is shut down cleanly and the session folds to a deadline result
  # (`PhaseResult.exhausted?/1`). The outer `AgentServer.call` timeout is
  # derived from it (`PhaseSession.call_timeout/1`), never configured apart.
  phase_timeout: :timer.minutes(50),
  # Per-task extension for an implement chunk: a chunk's deadline is
  # `max(phase_timeout, implement_chunk_timeout_per_task * task_count)`, so a
  # 23-task foundational task-phase gets ~92 min while a 6-task setup phase
  # keeps the floor. Sized from mod-player 003: ~2.2 min/task observed for
  # dense Rust tasks with tests; 4 leaves headroom for `cargo test` runs.
  implement_chunk_timeout_per_task: :timer.minutes(4),
  # USD per million tokens, keyed by the FULL model id (never the `opus`/`sonnet` alias: an
  # alias resolves through ANTHROPIC_DEFAULT_*_MODEL and can change the real model without
  # changing the key). Read from https://platform.claude.com/docs/en/about-claude/pricing on
  # 2026-11-30; `cache_write` is the 5-minute write price. Used by `Cost` only when a provider
  # reports tokens but no cost; a model missing here (or with a class missing) is estimated.
  model_prices: %{
    "claude-opus-5-5" => %{input: 4.0, output: 20.0, cache_read: 0.20, cache_write: 5.0},
    "claude-sonnet-5-5" => %{input: 2.0, output: 10.0, cache_read: 0.10, cache_write: 2.5}
  },
  # Retries for a phase that fails transiently (server/API drop, incomplete
  # stream) before the feature is failed. Real errors are never retried.
  phase_max_retries: 1,
  # Consecutive no-progress attempts on one task-phase before it is judged
  # stuck (FR-013). Feature 015 — implement phase chunking. 3, not 2: progress
  # is only visible as checked tasks in tasks.md, so one session that dies at
  # the turn cap mid-task looks identical to one that achieved nothing.
  implement_no_progress_limit: 3,
  # Session-ceiling formula (FR-013a): per_task_phase * task_phase_count +
  # headroom, frozen at implement-step start. Feature 015.
  implement_sessions_per_task_phase: 2,
  implement_sessions_headroom: 4,
  # Analyze auto-remediation loop (feature 017) — on by default. A bounded
  # pre-gate corrective step runs against at-or-above-threshold findings
  # before the analyze gate decides. See Remediation.Settings.validate/1 for
  # the single validation point (FR-011); these are only defaults.
  auto_remediation: true,
  auto_remediation_threshold: :high,
  auto_remediation_attempt_limit: 2,
  auto_remediation_model: nil,
  # Exhaustion policy (feature 021) — read only when the attempt limit above is
  # reached with residual findings still at or above the threshold. Default
  # :escalate reproduces today's behaviour byte-for-byte; :proceed lets the
  # gate advance instead. See Remediation.Settings.validate/1 for the single
  # validation point (FR-010); this is only the default.
  auto_remediation_exhaustion_policy: :escalate,
  # Per-phase USD cost estimates. Used as a FALLBACK only — the Claude adapter
  # emits a :usage event with actual cost_usd when the CLI reports
  # total_cost_usd; the estimate is recorded when it does not.
  #
  # Recalibrated 2026-07-15 from a live single-phase smoke: `/speckit.specify`
  # for feature 001 cost $0.63 actual vs the old $0.20 estimate (3.15x under).
  # `specify` is the one measured phase; the rest are the old estimates scaled by
  # that 3.15x factor — PROVISIONAL, refine after a full-pipeline live run
  # (esp. `implement`, which dominates and is the least like `specify`).
  # Per-feature sum ~= $14.82.
  cost_estimates: %{
    specify: 0.63,
    clarify: 1.26,
    plan: 1.89,
    tasks: 0.95,
    analyze: 1.26,
    implement: 7.88,
    converge: 0.95,
    describe: 0.15,
    # NEW (feature 017) — runs on the analyze model (FR-009b, SC-008).
    auto_remediation: 1.26,
    # NEW (feature 017) — closes a pre-existing 0.0 hole: 013's operator
    # pre-phase remediation step had no estimate at all (research R6).
    remediation: 0.95,
    # 070 — PROVISIONAL, mirroring the phase of the same model and shape (no live run yet).
    assess: 1.26,
    review: 1.26,
    fix: 1.89,
    test: 0.95
  },
  # Pinned Spec Kit CLI tag (drift diagnosis).
  speckit_version: "v1.4.2"

# Test repos carry fake remotes (`git@example.com:...`): never fetch from them.
# After the defaults above on purpose — later `config :autonomous` wins.
if config_env() == :test do
  config :autonomous,
    refresh_base: false,
    # 066: the stub harness (provider `amp`, over FakeAcp) exists only in tests.
    harness_dirs: [Path.expand("../test/support/harnesses", __DIR__)]
end
