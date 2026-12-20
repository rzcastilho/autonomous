defmodule Autonomous.Web.RunDefaultsView do
  @moduledoc """
  Rows of the Configuration "run defaults" group (feature 059, contracts/console-sources.md):
  one per `[run]` key other than the per-phase models, each with its dotted key and the value
  a run started now would use (`Config` accessors, which hold the file value when the target
  declared one) and its source, `:file` or `:default` (`SettingSource.config_source/2`; an option
  or recorded value never applies to a run started now). Pure apart from reading those accessors
  and the boot snapshot.
  """

  alias Autonomous.{Bugfix, Config, RunDefaults, SettingSource}

  @type row :: %{key: String.t(), value: String.t(), source: :file | :default}

  @doc "Rows in `RunDefaults.keys/0` order, models excluded (they have their own fieldset)."
  @spec rows() :: [row()]
  def rows do
    ctx = %{snapshot: RunDefaults.current(), live_edited: models_live_edited()}

    for %{key: key} = row <- raw_rows() do
      Map.put(row, :source, SettingSource.config_source(key, ctx))
    end
  end

  @doc "Source of each phase's model (`:live_edit | :file | :default`), for the models fieldset chips."
  @spec model_sources([atom()]) :: %{atom() => :live_edit | :file | :default}
  def model_sources(phases) do
    ctx = %{snapshot: RunDefaults.current(), live_edited: models_live_edited()}
    Map.new(phases, &{&1, SettingSource.config_source("run.models.#{&1}", ctx)})
  end

  @doc """
  Source of each harness route (`:file | :default`), for the "Harness routing" rows (feature 066):
  `:file` when the target file sets the key's own route or `run.harness.default`, else `:default`
  (the built-in harness). A route is never a live edit.
  """
  @spec harness_sources([atom()]) :: %{atom() => :file | :default}
  def harness_sources(keys) do
    snapshot = RunDefaults.current()
    default_set? = RunDefaults.set?(snapshot, "run.harness.default")

    Map.new(keys, fn key ->
      file? = default_set? or RunDefaults.set?(snapshot, "run.harness.#{key}")
      {key, if(file?, do: :file, else: :default)}
    end)
  end

  defp models_live_edited, do: Application.get_env(:autonomous, :models_live_edited, MapSet.new())

  defp raw_rows do
    [
      row("run.plan_stack", plan_stack(Config.plan_stack())),
      row("run.analyze.auto_remediation", Config.auto_remediation?()),
      row("run.analyze.auto_remediation_threshold", Config.auto_remediation_threshold()),
      row("run.analyze.auto_remediation_attempt_limit", Config.auto_remediation_attempt_limit()),
      row("run.analyze.auto_remediation_model", Config.auto_remediation_model() || "unset"),
      row(
        "run.analyze.auto_remediation_exhaustion_policy",
        Config.auto_remediation_exhaustion_policy()
      ),
      row("run.clarify.interactive", Config.interactive_clarify?()),
      row("run.clarify.answer_timeout_s", Config.clarify_answer_timeout_s()),
      row("run.clarify.max_rounds", Config.clarify_max_rounds()),
      row("run.limits.phase_timeout_min", minutes(Config.phase_timeout())),
      row(
        "run.limits.implement_chunk_timeout_per_task_min",
        minutes(Config.implement_chunk_timeout_per_task())
      ),
      row(
        "run.bugfix.max_attempts",
        Config.bugfix_max_attempts() || Bugfix.default_max_attempts()
      ),
      row(
        "run.bugfix.max_refixes",
        Config.bugfix_max_refixes() || Bugfix.default_max_refixes()
      ),
      row("run.bugfix.accept_deferred", Config.bugfix_accept_deferred() || false)
    ]
  end

  defp row(key, value), do: %{key: key, value: to_string(value), source: nil}

  defp plan_stack([]), do: "none"
  defp plan_stack(stack), do: Enum.join(stack, ", ")

  defp minutes(ms), do: div(ms, 60_000)
end
