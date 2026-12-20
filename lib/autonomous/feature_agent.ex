defmodule Autonomous.FeatureAgent do
  @moduledoc """
  A Jido agent owning one feature's run.

  It is a passive state holder: the `FeatureRunner` drives it synchronously via
  `Jido.AgentServer.call/3`, one signal per phase. State fields:

    * `feature` / `worktree` / `ledger` — seeded by `feature.init`.
    * `layout` — the run's resolved `%Layout{}` (FR-011, 012), seeded by
      `feature.init`; threaded into `PhaseRequest.build/3` for the
      worktree-relative breakdown ref.
    * `phase` — the phase last run.
    * `resume_phase` — the phase the run started at (fixed at init, unlike
      `phase` which advances); `resume_prompt` — an optional operator note
      carried alongside it. Both are a stable anchor for future prompt
      injection (state only — no phase request is altered by this feature).
    * `resume_attempt` — (072, FR-022) for a bug fix, the attempt the run was resumed in (fixed at
      init); `nil` for a spec-driven feature. The operator's guidance reaches only that attempt.
    * `session_id` — Claude session id, carried forward for resume.
    * `status` — `:pending → :running →` terminal (`:done | :escalated |
      :halted | :failed`), set by `feature.finalize`.
    * `last_outcome` / `last_signals` / `last_result` — the most recent phase
      run, consumed by the runner to compute `Pipeline.next/3`.
    * `analyze_remediation` — the analyze auto-remediation loop's provenance
      for this feature run (`%{attempts_used:, limit:, threshold:, enabled:}`),
      patched onto the agent snapshot `AnalyzeRunner` returns and read by
      `FeatureRunner` for the checkpoint's optional `analyze_remediation` key.
      `nil` whenever the loop made no attempt (017).
    * `run_key` / `conversations` — (040) the store `{repo_id, run_id}` used to
      build each session's `ConversationIdentity`, and the refs the last
      session-driving call produced (overwritten per call; accumulated across
      retries by the caller).
    * `run_context` — (066) the run's captured `RunContext` (or `nil`); `HarnessRoute` reads the
      harness routes from it at every session site.
    * `history` — reverse-chronological per-phase entries.
    * `cost_total` — accumulated recorded spend for this feature.
  """

  use Jido.Agent,
    name: "feature",
    description: "Owns a single feature's Spec Kit pipeline run",
    schema: [
      feature: [type: :any, default: nil],
      worktree: [type: :any, default: nil],
      ledger: [type: :any, default: nil],
      layout: [type: :any, default: nil],
      run_key: [type: :any, default: nil],
      conversations: [type: {:list, :any}, default: []],
      phase: [type: :atom, default: nil],
      resume_phase: [type: :atom, default: nil],
      resume_prompt: [type: :string, default: nil],
      resume_attempt: [type: {:or, [nil, :pos_integer]}, default: nil],
      remediation_prompt: [type: {:or, [nil, :string]}, default: nil],
      remediation_model: [type: {:or, [nil, :string]}, default: nil],
      run_context: [type: :any, default: nil],
      session_id: [type: :string, default: nil],
      status: [type: :atom, default: :pending],
      last_outcome: [type: :atom, default: nil],
      last_signals: [type: :map, default: %{}],
      last_result: [type: :any, default: nil],
      terminal_reason: [type: :any, default: nil],
      analyze_remediation: [type: :any, default: nil],
      history: [type: {:list, :any}, default: []],
      cost_total: [type: :float, default: 0.0]
    ],
    signal_routes: [
      {"feature.init", Autonomous.Actions.InitFeature},
      {"phase.run", Autonomous.Actions.RunFeaturePhase},
      {"remediation.run", Autonomous.Actions.RunRemediation},
      {"auto_remediation.run", Autonomous.Actions.RunAutoRemediation},
      {"feature.finalize", Autonomous.Actions.FinalizeFeature}
    ]
end
