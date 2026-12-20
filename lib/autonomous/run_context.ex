defmodule Autonomous.RunContext do
  @moduledoc """
  The fourteen run-shaping settings captured at `run/1` time and reapplied on
  `resume/2`. Pure value object — no IO beyond reading `Config` in
  `capture/1`. Excludes secrets/credentials by construction (FR-011): only
  bool/number/string/list-of-string fields exist.

  Every run is a stacked sequential run (FR-006, FR-007) — there is no run
  mode or concurrency setting to capture.

  See `specs/007-resume-self-sufficient/contracts/run_context.md`,
  and `specs/017-analyze-auto-remediation/contracts/checkpoint-analyze-remediation.md`.
  039: `budget_usd` and `containment_profile` are retired — a pre-039 record
  carrying either key still decodes; both are ignored.

  066: `harness_default` and `harness_routes` (`run.harness.default`, `run.harness.<key>`) name the
  harness each session runs on. Both stay `nil` when nothing routes (a pre-066 record decodes to
  that, i.e. the built-in default harness: `Autonomous.HarnessRoute`). Unlike models, routes are
  checkpointed: a resumed feature keeps its harness unless a run option overrides the key.

  070: `bugfix_max_attempts` (`run.bugfix.max_attempts`) stays `nil` unless something sets it —
  the facade records the default only for a run holding a bugfix feature, so a spec-driven
  record is unchanged. 072 adds `bugfix_max_refixes` (`run.bugfix.max_refixes`) and
  `bugfix_accept_deferred` (`run.bugfix.accept_deferred`) on the same terms.
  """

  alias Autonomous.Config

  defstruct plan_stack: nil,
            pr_base: nil,
            pr_remote: nil,
            auto_remediation: nil,
            auto_remediation_threshold: nil,
            auto_remediation_attempt_limit: nil,
            auto_remediation_model: nil,
            auto_remediation_exhaustion_policy: nil,
            interactive_clarify: nil,
            clarify_answer_timeout_s: nil,
            clarify_max_rounds: nil,
            harness_default: nil,
            harness_routes: nil,
            bugfix_max_attempts: nil,
            bugfix_max_refixes: nil,
            bugfix_accept_deferred: nil

  @type t :: %__MODULE__{
          plan_stack: [String.t()] | nil,
          pr_base: String.t() | nil,
          pr_remote: String.t() | nil,
          auto_remediation: boolean() | nil,
          auto_remediation_threshold: String.t() | nil,
          auto_remediation_attempt_limit: pos_integer() | nil,
          auto_remediation_model: String.t() | nil,
          auto_remediation_exhaustion_policy: String.t() | nil,
          interactive_clarify: boolean() | nil,
          clarify_answer_timeout_s: pos_integer() | nil,
          clarify_max_rounds: pos_integer() | nil,
          harness_default: String.t() | nil,
          harness_routes: %{String.t() => String.t()} | nil,
          bugfix_max_attempts: pos_integer() | nil,
          bugfix_max_refixes: non_neg_integer() | nil,
          bugfix_accept_deferred: boolean() | nil
        }

  @keys [
    :plan_stack,
    :pr_base,
    :pr_remote,
    :auto_remediation,
    :auto_remediation_threshold,
    :auto_remediation_attempt_limit,
    :auto_remediation_model,
    :auto_remediation_exhaustion_policy,
    :interactive_clarify,
    :clarify_answer_timeout_s,
    :clarify_max_rounds,
    :harness_default,
    :harness_routes,
    :bugfix_max_attempts,
    :bugfix_max_refixes,
    :bugfix_accept_deferred
  ]

  @doc "The recorded setting keys, in capture order — the console's allowlist (033)."
  @spec keys() :: [atom()]
  def keys, do: @keys

  @doc "Resolves each field from `opts`, falling back to live `Config` — the capture boundary."
  @spec capture(keyword()) :: t()
  def capture(opts) do
    %__MODULE__{
      plan_stack: Keyword.get(opts, :plan_stack, Config.plan_stack()),
      pr_base: Keyword.get(opts, :pr_base, Config.pr_base()),
      pr_remote: Keyword.get(opts, :pr_remote, Config.pr_remote()),
      auto_remediation: Keyword.get(opts, :auto_remediation, Config.auto_remediation?()),
      auto_remediation_threshold:
        opts
        |> Keyword.get(:auto_remediation_threshold, Config.auto_remediation_threshold())
        |> stringify_threshold(),
      auto_remediation_attempt_limit:
        Keyword.get(
          opts,
          :auto_remediation_attempt_limit,
          Config.auto_remediation_attempt_limit()
        ),
      auto_remediation_model:
        Keyword.get(opts, :auto_remediation_model, Config.auto_remediation_model()),
      auto_remediation_exhaustion_policy:
        opts
        |> Keyword.get(
          :auto_remediation_exhaustion_policy,
          Config.auto_remediation_exhaustion_policy()
        )
        |> stringify_policy(),
      interactive_clarify: Keyword.get(opts, :interactive_clarify, Config.interactive_clarify?()),
      clarify_answer_timeout_s:
        Keyword.get(opts, :clarify_answer_timeout_s, Config.clarify_answer_timeout_s()),
      clarify_max_rounds: Keyword.get(opts, :clarify_max_rounds, Config.clarify_max_rounds()),
      harness_default: Keyword.get(opts, :harness_default, Config.harness_default()),
      harness_routes: capture_routes(opts),
      bugfix_max_attempts: Keyword.get(opts, :bugfix_max_attempts, Config.bugfix_max_attempts()),
      bugfix_max_refixes: Keyword.get(opts, :bugfix_max_refixes, Config.bugfix_max_refixes()),
      bugfix_accept_deferred:
        Keyword.get(opts, :bugfix_accept_deferred, Config.bugfix_accept_deferred())
    }
  end

  # Per key: run option (or recorded value, merged in by `merge_detailed/2`) over the file's
  # routes. `nil` when no key is routed, so a Claude-only run records nothing (066).
  defp capture_routes(opts) do
    case Map.merge(Config.harness_routes() || %{}, Keyword.get(opts, :harness_routes) || %{}) do
      routes when map_size(routes) == 0 -> nil
      routes -> routes
    end
  end

  # The threshold is stored as a string (JSON-encoded into the manifest and
  # checkpoints) — never an atom, since `String.to_atom/1` on file-sourced
  # content is banned repo-wide (research R4). Only ever atom -> string here,
  # never the reverse.
  defp stringify_threshold(nil), do: nil
  defp stringify_threshold(value) when is_binary(value), do: value
  defp stringify_threshold(value) when is_atom(value), do: Atom.to_string(value)

  # Same treatment as stringify_threshold/1, for the exhaustion policy
  # (feature 021, research R3).
  defp stringify_policy(nil), do: nil
  defp stringify_policy(value) when is_binary(value), do: value
  defp stringify_policy(value) when is_atom(value), do: Atom.to_string(value)

  @doc """
  JSON-ready, string-keyed map of exactly the recorded settings, for the checkpoint. The two
  harness keys (066) and the bugfix attempt limit (070) are written only once set, so a run that
  routes nothing and fixes no bug records the same eleven keys it always did.
  """
  @spec to_map(t()) :: %{String.t() => term()}
  def to_map(%__MODULE__{} = ctx) do
    base = %{
      "plan_stack" => ctx.plan_stack,
      "pr_base" => ctx.pr_base,
      "pr_remote" => ctx.pr_remote,
      "auto_remediation" => ctx.auto_remediation,
      "auto_remediation_threshold" => ctx.auto_remediation_threshold,
      "auto_remediation_attempt_limit" => ctx.auto_remediation_attempt_limit,
      "auto_remediation_model" => ctx.auto_remediation_model,
      "auto_remediation_exhaustion_policy" => ctx.auto_remediation_exhaustion_policy,
      "interactive_clarify" => ctx.interactive_clarify,
      "clarify_answer_timeout_s" => ctx.clarify_answer_timeout_s,
      "clarify_max_rounds" => ctx.clarify_max_rounds
    }

    for {key, value} <- [
          {"harness_default", ctx.harness_default},
          {"harness_routes", ctx.harness_routes},
          {"bugfix_max_attempts", ctx.bugfix_max_attempts},
          {"bugfix_max_refixes", ctx.bugfix_max_refixes},
          {"bugfix_accept_deferred", ctx.bugfix_accept_deferred}
        ],
        value != nil,
        into: base,
        do: {key, value}
  end

  @doc """
  Tolerant decode: `nil`/`%{}` → all-nil struct. Partial map → only present
  keys populated. Never raises. 039: a pre-039 record's `"budget_usd"` and
  `"containment_profile"` keys are ignored.
  """
  @spec from_map(map() | nil) :: t()
  def from_map(nil), do: %__MODULE__{}

  def from_map(map) when is_map(map) do
    %__MODULE__{
      plan_stack: Map.get(map, "plan_stack"),
      pr_base: Map.get(map, "pr_base"),
      pr_remote: Map.get(map, "pr_remote"),
      auto_remediation: Map.get(map, "auto_remediation"),
      auto_remediation_threshold: Map.get(map, "auto_remediation_threshold"),
      auto_remediation_attempt_limit: Map.get(map, "auto_remediation_attempt_limit"),
      auto_remediation_model: Map.get(map, "auto_remediation_model"),
      auto_remediation_exhaustion_policy: Map.get(map, "auto_remediation_exhaustion_policy"),
      interactive_clarify: Map.get(map, "interactive_clarify"),
      clarify_answer_timeout_s: Map.get(map, "clarify_answer_timeout_s"),
      clarify_max_rounds: Map.get(map, "clarify_max_rounds"),
      harness_default: Map.get(map, "harness_default"),
      harness_routes: Map.get(map, "harness_routes"),
      bugfix_max_attempts: Map.get(map, "bugfix_max_attempts"),
      bugfix_max_refixes: Map.get(map, "bugfix_max_refixes"),
      bugfix_accept_deferred: Map.get(map, "bugfix_accept_deferred")
    }
  end

  @doc """
  Precedence explicit `opts` > recorded > (absent — `run/1` falls to live
  Config). Returns `{merged_opts, fell_back_keys}`; never overrides a
  caller-supplied opt, never injects a `nil`, order-independent. The retired
  `budget_usd`/`containment_profile` (039) are not `@keys`, so a pre-039
  record's values are never carried forward.
  """
  @spec merge(keyword(), t()) :: {keyword(), [atom()]}
  def merge(opts, %__MODULE__{} = recorded) do
    {merged, fell_back, _taken} = merge_detailed(opts, recorded)
    {merged, fell_back}
  end

  @doc """
  `merge/2` plus the keys it took from the record (feature 059, `SettingSource`
  needs them). Value semantics are identical: `{merged_opts, fell_back, taken}`,
  `taken` being the keys absent from `opts` whose recorded value was non-nil.
  """
  @spec merge_detailed(keyword(), t()) :: {keyword(), [atom()], [atom()]}
  def merge_detailed(opts, %__MODULE__{} = recorded) do
    {merged, fell_back, taken} =
      Enum.reduce(@keys, {opts, [], []}, fn key, {acc_opts, fell_back, taken} ->
        cond do
          # 066: routes merge per key — a run option overrides the recorded routes it names,
          # the other recorded routes stay.
          key == :harness_routes ->
            merge_routes(acc_opts, recorded, fell_back, taken)

          Keyword.has_key?(acc_opts, key) ->
            {acc_opts, fell_back, taken}

          not is_nil(Map.get(recorded, key)) ->
            {Keyword.put(acc_opts, key, Map.get(recorded, key)), fell_back, [key | taken]}

          true ->
            {acc_opts, [key | fell_back], taken}
        end
      end)

    {merged, Enum.reverse(fell_back), Enum.reverse(taken)}
  end

  defp merge_routes(opts, recorded, fell_back, taken) do
    given = Keyword.get(opts, :harness_routes) || %{}
    kept = recorded.harness_routes || %{}

    case Map.merge(kept, given) do
      merged when map_size(merged) == 0 ->
        {opts, [:harness_routes | fell_back], taken}

      merged ->
        taken = if map_size(kept) > 0, do: [:harness_routes | taken], else: taken
        {Keyword.put(opts, :harness_routes, merged), fell_back, taken}
    end
  end
end
