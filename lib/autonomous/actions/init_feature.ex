defmodule Autonomous.Actions.InitFeature do
  @moduledoc """
  Seed a `FeatureAgent`'s state with its feature, worktree, and ledger, and set
  it running at the first pipeline phase. Routed by the `"feature.init"` signal.
  """

  use Jido.Action,
    name: "init_feature",
    description: "Seed feature + worktree into the agent state",
    schema: [
      feature: [type: :any, required: true],
      worktree: [type: :any, default: nil],
      ledger: [type: :any, default: nil],
      layout: [type: :any, default: nil],
      run_key: [type: :any, default: nil],
      phase: [type: :atom, default: nil],
      # `type: :string, default: nil` fails Jido's schema validation on an
      # omitted key — it fills the default in and then validates it against
      # the declared type, so `nil` (a valid, intended default) trips
      # "expected string, got: nil". `{:or, [nil, :string]}` accepts both.
      resume_prompt: [type: {:or, [nil, :string]}, default: nil],
      # 072: the attempt a resumed bug fix carries on in; `nil` for a spec-driven feature.
      resume_attempt: [type: {:or, [nil, :pos_integer]}, default: nil],
      remediation_prompt: [type: {:or, [nil, :string]}, default: nil],
      remediation_model: [type: {:or, [nil, :string]}, default: nil],
      run_context: [type: :any, default: nil]
    ]

  alias Autonomous.Pipeline

  @impl true
  def run(params, _context) do
    phase = params.phase || Pipeline.first()

    {:ok,
     %{
       feature: params.feature,
       worktree: params.worktree,
       ledger: Map.get(params, :ledger),
       layout: Map.get(params, :layout),
       run_key: Map.get(params, :run_key),
       conversations: [],
       phase: phase,
       resume_phase: phase,
       resume_prompt: params.resume_prompt,
       resume_attempt: Map.get(params, :resume_attempt),
       remediation_prompt: params.remediation_prompt,
       remediation_model: params.remediation_model,
       run_context: Map.get(params, :run_context),
       status: :running,
       history: []
     }}
  end
end
