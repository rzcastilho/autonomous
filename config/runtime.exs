import Config

# ---------------------------------------------------------------------------
# Runtime configuration — evaluated at boot, NOT at compile time.
#
# Everything here is driven by environment variables with sane defaults, so a
# run can be steered without editing code.
#
# Applied in every env EXCEPT :test. `:test` keeps the compile-time defaults
# (config/config.exs) so the deterministic suite can never be steered by a
# stray env var. This block used to be gated on `:prod` alone, which meant the
# startup path the runbook actually documents (`iex -S mix`, i.e. :dev) silently
# ignored every AUTONOMOUS_* var — including AUTONOMOUS_REPO, leaving the orchestrator
# pointed at its own repo (`repo: "."` from config.exs) with no backlog to run.
#
# AUTONOMOUS_REPO is REQUIRED in :prod (raises at boot, so a production run can
# never silently point at the wrong repo); elsewhere it is an optional override
# of the compile-time default.
# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# 048: publishing credentials never reach an agent session. The four variables
# are captured into app env here and removed from the VM's OS environment —
# this file is evaluated before any application starts, so the :erlexec port
# program (the parent of every `claude` session) never sees them. The
# orchestrator's own git/gh calls get them back explicitly through
# Autonomous.PublishAuth.command_env/3. Outside the :test gate on purpose, so the
# test VM boots without them too.
# ---------------------------------------------------------------------------
publish_env =
  Map.new(~w(SSH_AUTH_SOCK GH_CONFIG_DIR GH_TOKEN GITHUB_TOKEN), fn name ->
    value = System.get_env(name)
    System.delete_env(name)
    {name, if(value in [nil, ""], do: nil, else: value)}
  end)

config :autonomous, :publish_env, publish_env

# ---------------------------------------------------------------------------
# 054: the declared environment (JSON v1) the wrapper hands the container. Captured
# once here and deleted from the OS env, like the publishing variables above, so no
# session inherits it and the value is fixed for the life of the VM. Outside the
# :test gate on purpose. Decoded by Autonomous.DeclaredEnvironment.
# ---------------------------------------------------------------------------
declared_environment = System.get_env("AUTONOMOUS_DECLARED_ENV")
System.delete_env("AUTONOMOUS_DECLARED_ENV")

config :autonomous,
       :declared_environment,
       if(declared_environment in [nil, ""], do: nil, else: declared_environment)

# ---------------------------------------------------------------------------
# 059: the target's run defaults (JSON v1 from the `[run]` table of .autonomous.toml). Captured
# once here and deleted from the OS env, like the declared environment above, so no session
# inherits it and the value is fixed for the life of the VM. Outside the :test gate on purpose.
# Decoded and applied by Autonomous.RunDefaults.boot!/0.
# ---------------------------------------------------------------------------
run_defaults = System.get_env("AUTONOMOUS_RUN_DEFAULTS")
System.delete_env("AUTONOMOUS_RUN_DEFAULTS")

config :autonomous,
       :run_defaults_raw,
       if(run_defaults in [nil, ""], do: nil, else: run_defaults)

if config_env() != :test do
  # 019: every run is a stacked sequential run — AUTONOMOUS_PR_WORKFLOW and
  # AUTONOMOUS_MAX_CONCURRENCY named a run-shape decision that no longer exists.
  # Retired settings are refused, not silently ignored — set at all (any
  # value, including "false"/"0") aborts boot naming the retired setting
  # (contracts/run-start.md § Environment and stored configuration).
  if System.get_env("AUTONOMOUS_PR_WORKFLOW") do
    raise """
    AUTONOMOUS_PR_WORKFLOW is retired (019: every run is a stacked sequential \
    run — there is no other shape to toggle). Remove it from the environment.
    """
  end

  if System.get_env("AUTONOMOUS_MAX_CONCURRENCY") do
    raise """
    AUTONOMOUS_MAX_CONCURRENCY is retired (019: one feature runs at a time, \
    structurally — there is no concurrency setting). Remove it from the \
    environment.
    """
  end

  # 039: cost is informational (runs never stop on spend) and there is one
  # containment behaviour — both former knobs are refused the same way.
  if System.get_env("AUTONOMOUS_BUDGET_USD") do
    raise """
    AUTONOMOUS_BUDGET_USD is retired (039: cost is informational; runs never \
    stop on spend). Remove it from the environment.
    """
  end

  if System.get_env("AUTONOMOUS_CONTAINMENT_PROFILE") do
    raise """
    AUTONOMOUS_CONTAINMENT_PROFILE is retired (039: there is one containment \
    behaviour; run in the container). Remove it from the environment.
    """
  end

  # 059: the plan stack moved to `run.plan_stack` in the target's .autonomous.toml.
  # Refused at any value (empty included), like the other retired variables.
  if System.get_env("AUTONOMOUS_PLAN_STACK") do
    raise """
    AUTONOMOUS_PLAN_STACK is retired (059): declare run.plan_stack in the target's .autonomous.toml.
    Remove it from the environment.
    """
  end

  # 047/051: attachment and issue limits for a single-spec run. A bad value raises at first
  # use (Config.positive!/2), it never falls back.
  for {env, key} <- [
        {"AUTONOMOUS_ATTACHMENT_MAX_FILES", :attachment_max_files},
        {"AUTONOMOUS_ATTACHMENT_MAX_FILE_BYTES", :attachment_max_file_bytes},
        {"AUTONOMOUS_ATTACHMENT_MAX_TOTAL_BYTES", :attachment_max_total_bytes},
        {"AUTONOMOUS_ISSUE_BODY_MAX_BYTES", :issue_body_max_bytes},
        {"AUTONOMOUS_ISSUE_READ_TIMEOUT_MS", :issue_read_timeout_ms}
      ] do
    case System.get_env(env) do
      nil ->
        :ok

      raw ->
        case Integer.parse(raw) do
          {n, ""} when n > 0 ->
            config :autonomous, [{key, n}]

          _ ->
            raise "#{env} must be a positive integer, got: #{inspect(raw)}"
        end
    end
  end

  # Target Spec Kit repo the orchestrator drives.
  case config_env() do
    :prod ->
      config :autonomous, repo: System.fetch_env!("AUTONOMOUS_REPO")

    _ ->
      # Only override when set, so an unset var leaves config/config.exs's
      # default in place rather than pinning a second copy of it here.
      if repo = System.get_env("AUTONOMOUS_REPO") do
        config :autonomous, repo: repo
      end
  end

  config :autonomous,
    # Root base branch for the first feature's PR (later features stack on the
    # prior branch).
    pr_base: System.get_env("AUTONOMOUS_PR_BASE") || "main",
    # Remote to push feature branches to and to preflight.
    pr_remote: System.get_env("AUTONOMOUS_PR_REMOTE") || "origin"

  # 031: container instance wiring. The wrapper/entrypoint export these from
  # the derivation in Autonomous.Instance (never recomputed in shell). Unset on
  # a host `mix compile`/`mix test` run, which leaves the defaults in place.
  if root = System.get_env("AUTONOMOUS_ROOT") do
    config :autonomous, autonomous_root: root
  end

  if store_dir = System.get_env("AUTONOMOUS_STORE_DIR") do
    config :autonomous, store_dir: store_dir
  end

  # Console. The image sets AUTONOMOUS_CONSOLE_IP=0.0.0.0 so the published port
  # is reachable; Compose binds the host side to 127.0.0.1 only (FR-021). The
  # host port is random or chosen, so origin checks ignore the port.
  console_host = System.get_env("AUTONOMOUS_CONSOLE_HOST") || "localhost"

  console_ip =
    case System.get_env("AUTONOMOUS_CONSOLE_IP") do
      nil ->
        nil

      ip ->
        case :inet.parse_address(String.to_charlist(ip)) do
          {:ok, parsed} -> parsed
          {:error, _} -> raise "AUTONOMOUS_CONSOLE_IP is not an IP address: #{inspect(ip)}"
        end
    end

  console_port =
    case System.get_env("AUTONOMOUS_CONSOLE_PORT") do
      nil -> 4000
      port -> String.to_integer(port)
    end

  http = [port: console_port]
  http = if console_ip, do: Keyword.put(http, :ip, console_ip), else: http

  config :autonomous, Autonomous.Web.Endpoint,
    url: [host: console_host],
    http: http,
    check_origin: Enum.uniq(["//localhost", "//127.0.0.1", "//" <> console_host])

  if System.get_env("PHX_SERVER") in ["true", "1"] do
    config :autonomous, Autonomous.Web.Endpoint, server: true
  end

  # The release must not boot on the compile-time placeholder secret (FR-022).
  secret = System.get_env("AUTONOMOUS_SECRET_KEY_BASE")

  if config_env() == :prod and (is_nil(secret) or byte_size(secret) < 64) do
    raise """
    AUTONOMOUS_SECRET_KEY_BASE is required for the release (generate one with \
    "openssl rand -base64 48")\
    """
  end

  if secret do
    config :autonomous, Autonomous.Web.Endpoint, secret_key_base: secret
  end

  # Model pin: the session model takes aliases (opus/sonnet); pin the
  # alias -> full-model mapping via these env vars for reproducibility (see
  # docs/harness-contract.md). Set them in the run environment, e.g.:
  #   ANTHROPIC_DEFAULT_OPUS_MODEL=claude-opus-4-8
  #   ANTHROPIC_DEFAULT_SONNET_MODEL=claude-sonnet-5
end
