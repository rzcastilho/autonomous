defmodule Autonomous.SettingSource do
  @moduledoc """
  Where a run setting's value came from (feature 059, data-model §3, research R8).

  Pure. Two questions, two functions:

    * `capture_sources/3` — for the nine recorded run settings of a run record (plus, 070, the
      bugfix attempt limit once something sets it): the source label stored with the run
      (`"run_option" | "recorded" | "file" | "default"`).
    * `config_source/2` — for the Configuration page, which shows what a run started now
      would use: `:live_edit | :file | :default` (an option or a recorded value never
      applies there).

  A value equal to the default but declared in the file is still `file` (it is the
  declaration that counts, not the value).
  """

  alias Autonomous.RunDefaults

  # RunContext key => dotted `[run]` key. `pr_base`/`pr_remote` are not file-declarable
  # and have no entry, so they get no source.
  @file_keys %{
    plan_stack: "run.plan_stack",
    auto_remediation: "run.analyze.auto_remediation",
    auto_remediation_threshold: "run.analyze.auto_remediation_threshold",
    auto_remediation_attempt_limit: "run.analyze.auto_remediation_attempt_limit",
    auto_remediation_model: "run.analyze.auto_remediation_model",
    auto_remediation_exhaustion_policy: "run.analyze.auto_remediation_exhaustion_policy",
    interactive_clarify: "run.clarify.interactive",
    clarify_answer_timeout_s: "run.clarify.answer_timeout_s",
    clarify_max_rounds: "run.clarify.max_rounds",
    bugfix_max_attempts: "run.bugfix.max_attempts",
    bugfix_max_refixes: "run.bugfix.max_refixes",
    bugfix_accept_deferred: "run.bugfix.accept_deferred"
  }

  # 070: keys that carry a source only once set — a spec-driven run's sources are unchanged.
  @optional_keys [:bugfix_max_attempts, :bugfix_max_refixes, :bugfix_accept_deferred]

  @type stored :: String.t()
  @type shown :: :run_option | :recorded | :file | :default | :live_edit

  @doc "The recorded keys that carry a source, in `RunContext` order."
  @spec recorded_keys() :: [atom()]
  def recorded_keys do
    Enum.filter(Autonomous.RunContext.keys(), &Map.has_key?(@file_keys, &1))
  end

  @doc """
  Source per recorded key as a string-keyed map of stored labels.

  Order of precedence: `recorded_keys` (taken from the record on resume/continue) →
  `"recorded"`; key present in `opts` → `"run_option"`; declared by `snapshot` → `"file"`;
  otherwise `"default"`.
  """
  @spec capture_sources(keyword(), RunDefaults.t() | nil, [atom()]) :: %{stored() => stored()}
  def capture_sources(opts, snapshot, recorded_keys) do
    @file_keys
    |> Enum.filter(fn {key, dotted} ->
      key not in @optional_keys or key in recorded_keys or Keyword.has_key?(opts, key) or
        RunDefaults.set?(snapshot, dotted)
    end)
    |> Map.new(fn {key, dotted} ->
      label =
        cond do
          key in recorded_keys -> "recorded"
          Keyword.has_key?(opts, key) -> "run_option"
          RunDefaults.set?(snapshot, dotted) -> "file"
          true -> "default"
        end

      {Atom.to_string(key), label}
    end)
    |> Map.merge(harness_sources(opts, snapshot, recorded_keys))
  end

  # 066: `run.harness.default` and `run.harness.<key>` carry a source only for a route that
  # exists (run option, recorded value or file) — a run that routes nothing records no entry,
  # so its sources are as before.
  defp harness_sources(opts, snapshot, recorded_keys) do
    given = Keyword.get(opts, :harness_routes) || %{}
    filed = (snapshot && snapshot.harness.routes) || %{}

    routes =
      for key <- Enum.uniq(Map.keys(given) ++ Map.keys(filed)), into: %{} do
        label =
          cond do
            Map.has_key?(given, key) and :harness_routes in recorded_keys -> "recorded"
            Map.has_key?(given, key) -> "run_option"
            true -> "file"
          end

        {"run.harness." <> key, label}
      end

    default =
      cond do
        :harness_default in recorded_keys -> %{"run.harness.default" => "recorded"}
        is_binary(Keyword.get(opts, :harness_default)) -> %{"run.harness.default" => "run_option"}
        RunDefaults.set?(snapshot, "run.harness.default") -> %{"run.harness.default" => "file"}
        true -> %{}
      end

    Map.merge(default, routes)
  end

  @doc """
  The `sources` entries a resume/continue rewrites (`Store.Writer.record_resume_sources/2`):
  keys the merge took from the record → `"recorded"`; keys that fell through → `"file"` when
  the snapshot declares them, else `"default"`. Keys the caller passed explicitly are in
  neither list, so their stored entry is left as is.
  """
  @spec resume_updates([atom()], [atom()], RunDefaults.t() | nil) :: %{stored() => stored()}
  def resume_updates(taken, fell_back, snapshot) do
    recorded =
      for key <- taken,
          Map.has_key?(@file_keys, key),
          into: %{},
          do: {Atom.to_string(key), "recorded"}

    fell =
      for key <- fell_back,
          dotted = Map.get(@file_keys, key),
          key not in @optional_keys or RunDefaults.set?(snapshot, dotted),
          into: %{} do
        {Atom.to_string(key), if(RunDefaults.set?(snapshot, dotted), do: "file", else: "default")}
      end

    Map.merge(fell, recorded)
  end

  @doc """
  Source label for a dotted `[run]` key on the Configuration page. `ctx` is
  `%{snapshot: RunDefaults.t() | nil, live_edited: MapSet.t(atom())}`; only
  `run.models.<phase>` can be a `:live_edit`.
  """
  @spec config_source(String.t(), %{snapshot: RunDefaults.t() | nil, live_edited: Enumerable.t()}) ::
          :live_edit | :file | :default
  def config_source("run.models." <> phase = key, %{snapshot: snapshot, live_edited: edited}) do
    cond do
      Enum.any?(edited, &(Atom.to_string(&1) == phase)) -> :live_edit
      RunDefaults.set?(snapshot, key) -> :file
      true -> :default
    end
  end

  def config_source(key, %{snapshot: snapshot}) do
    if RunDefaults.set?(snapshot, key), do: :file, else: :default
  end

  @doc "Display label (`run option`, `recorded`, `file`, `default`, `live edit`)."
  @spec label(shown() | stored() | nil) :: String.t()
  def label(nil), do: "recorded"

  def label(source) when is_atom(source),
    do: source |> Atom.to_string() |> String.replace("_", " ")

  def label(source) when is_binary(source), do: String.replace(source, "_", " ")

  @doc "Stored label → atom for `data-source`; `nil`/unknown read as `:recorded` (pre-v11 records)."
  @spec normalize(term()) :: shown()
  def normalize("run_option"), do: :run_option
  def normalize("file"), do: :file
  def normalize("default"), do: :default
  def normalize("live_edit"), do: :live_edit
  def normalize(_), do: :recorded
end
