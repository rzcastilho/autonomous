defmodule Autonomous.Harness.Permission do
  @moduledoc """
  Pure permission decision for one ACP permission request (feature 065, research R5).

  Every tool is approved except the headless exclusions: `Agent` and `Task` background
  work into a subagent and let the model end its turn "waiting on results" (headless,
  ending the turn ends the session); `ScheduleWakeup` is the interactive `/loop`
  scheduler; `Monitor` is the background watcher a model reaches for after a command is
  moved to the background.

  The tool name comes from `Autonomous.Harness.Events.tool_name/2`, the rule `Events`
  uses for tool calls. Observed on claude-agent-acp 0.70.0 (`docs/harness-contract.md`
  Q1): the permission request carries no `_meta`, so the name is the `kind` map or the
  title's first word, and a subagent spawn raised no request at all — the prompt rule
  remains the control for that case.
  """

  alias Autonomous.Harness.Events
  alias Autonomous.HarnessCatalog

  @doc "The tools no headless session may reach, from the description of `harness` (default: the built-in default)."
  @spec headless_disallowed(String.t() | nil) :: [String.t()]
  def headless_disallowed(harness \\ nil), do: description(harness).headless_disallowed

  @doc """
  `:deny` for a headless-excluded tool, `:approve` for everything else (unknown tools included).
  The exclusions and the tool vocabulary are the description's (`headless_disallowed`, `tools`).
  """
  @spec decide(map() | term(), String.t() | nil) :: :approve | :deny
  def decide(tool_call, harness \\ nil) do
    d = description(harness)
    if Events.tool_name(tool_call, d.tools) in d.headless_disallowed, do: :deny, else: :approve
  end

  defp description(harness), do: HarnessCatalog.fetch!(harness || HarnessCatalog.default_name())
end
