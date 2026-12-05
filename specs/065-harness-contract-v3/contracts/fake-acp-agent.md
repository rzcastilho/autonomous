# Contract: fake ACP agent (hermetic tests)

`test/support/fake_acp/fake_acp_agent.py` — Python ≥ 3.11, stdlib only, executable. Launched by
the harness in place of `claude-agent-acp` through
`config :jido_harness, :provider_config, %{claude: %{acp_path: …, env: %{…}}}`, set by
`Autonomous.FakeAcp.configure/1`.

## Protocol subset

Answers `initialize`, `session/new`, `session/set_config_option` (records `model`),
`session/prompt` (plays the scenario, then returns `{"stopReason": …}`), `session/cancel`.
Sends `session/update` notifications and `session/request_permission` requests (reads the
client's answer).

## Scenario file (`AUTONOMOUS_FAKE_ACP_SCENARIO`)

```json
{
  "sessions": [
    {
      "exit_before_init": false,
      "exit_after_steps": null,
      "stderr": ["line written to stderr before the first step"],
      "steps": [
        {"text": "working"},
        {"thought": "…"},
        {"tool_call": {"id": "t1", "name": "Bash", "kind": "execute", "input": {"command": "ls"}}},
        {"permission": {"id": "t2", "name": "Agent", "kind": "other"}},
        {"tool_result": {"id": "t1", "status": "completed", "output": "a.txt"}},
        {"usage": {"inputTokens": 10, "outputTokens": 5, "cost": null}},
        {"write_file": {"path": "specs/x/plan.md", "content": "…"}},
        {"sleep_ms": 50}
      ],
      "stop_reason": "end_turn",
      "stall": false,
      "frame_bytes": null
    }
  ]
}
```

- `sessions[n]` is used by the n-th launched session (scripted retries, chunk sequences); the
  last entry repeats.
- `exit_before_init` exits 1 after writing `stderr` (⇒ `:start_failed`); `exit_after_steps: k`
  exits 1 after k steps (⇒ `:ended_early`); `stall` blocks forever after the steps (deadline
  tests); `frame_bytes: n` emits one update of n bytes (frame-limit test).
- `prompt_error: "<message>"` answers the turn with a JSON-RPC error (a failed model call; the
  agent process stays up): the harness reports `turn_failed` with that message — the transient
  server-drop shape.
- `rules` (top level, optional): `[{"match": "<substring>", ...session keys}]`. When a
  prompt arrives, the first rule whose `match` is a substring of it overrides that session's
  `steps` / `stop_reason` / `stderr` — prompt-dependent behaviour (a clarify reviewer that
  escalates, an analyze that reports a finding) without a scripted launch order.
- Step `{"phase_artifacts": true}` writes what the phase named by the prompt's slash command
  leaves in the worktree (`/speckit-specify|plan|tasks|implement`: spec.md, plan.md, tasks.md
  under the feature's spec dir, `lib/fake_feature_<spec-dir>.ex`; the dir is the one the specify prompt pins, else the one the worktree branch names); the artifact gates read the tree, not the
  transcript. The Python port of `FakeArtifacts`.
- Steps `{"append_file": {path, content}}`, `{"shell": [argv…]}` (run in the session cwd) and `{"check_off": "scoped"|"scoped_tick_only"|"first"}` (ticks tasks in `specs/001-fake/tasks.md`, else in `<spec dir>/tasks.md` of the worktree branch; `scoped` reads the prompt's `Implement ONLY the tasks in "Phase <n>:` and also writes `lib/fake_phase_<n>.ex`) replace the old inline fakes' dynamic side effects.
- `tool_call.name` is carried as `_meta.claudeCode.toolName` unless the scenario sets
  `"meta": false` (exercises the `kind` fallback).
- `write_file` writes relative to the session cwd (artifact gates, real worktree commits).
- Records to `<scenario>.received.json`: per session `{argv, env, cwd, model, prompt,
  permission_answers: [{id, outcome}]}` (asserted by `FakeAcp.received/0`).

## Helper (`Autonomous.FakeAcp`, test support)

`configure(scenario_map)`, `reset/0`, `received/0`, `scenario(:default | :backgrounded |
:stranded | :untrusted | :died_at_start | :died_mid | :stall | :priced_tokens | :reported_cost)`
— named builders that replace `FakeSdk.default_frames/1` and the inline fakes.
