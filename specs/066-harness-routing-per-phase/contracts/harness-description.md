# Contract: harness description file (`priv/harnesses/<name>.json`)

Read by `Autonomous.HarnessCatalog` (boot) and `scripts/target_file.py` (host, before any
container). Both MUST accept and refuse the same files (`harness_catalog_parity_test`). Adding a
harness (067–069) = one file here + its image recipe + its credential mounts; no change to the
pipeline, the gates, the recorder or the console (SC-005).

## Locations

| Environment | Directories read |
|---|---|
| prod / dev / container | `priv/harnesses/` |
| test | `priv/harnesses/` + `test/support/harnesses/` (`config :autonomous, :harness_dirs`; Python: `AUTONOMOUS_HARNESS_DIRS`, colon-separated, appended) |

A name present in two directories is a boot error.

## Shape (version 1)

```json
{
  "version": 1,
  "name": "claude",
  "label": "Claude Code",
  "provider": "claude",
  "integration": { "dir": ".claude/skills", "install": "specify init --here --ai claude" },
  "invocation": "/speckit-{command}",
  "models": {
    "accepted": ["opus", "sonnet"],
    "pattern": null,
    "defaults": {
      "specify": "sonnet", "clarify": "opus", "plan": "opus", "tasks": "sonnet",
      "analyze": "opus", "implement": "sonnet", "converge": "sonnet", "describe": "sonnet",
      "auto_remediation": "opus", "init": "opus"
    },
    "resolvable": ["opus", "sonnet", "haiku"],
    "resolve_env": "ANTHROPIC_DEFAULT_{ALIAS}_MODEL"
  },
  "approval": "permission_responder",
  "headless_disallowed": ["Agent", "Task", "ScheduleWakeup", "Monitor"],
  "credentials": {
    "env": ["CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN"],
    "login_files": [".claude/.credentials.json"]
  },
  "tools": { "meta_key": "claudeCode", "native": {} },
  "prompt_terms": {
    "tool:Read": "Read", "tool:Write": "Write", "tool:Edit": "Edit", "tool:Bash": "Bash",
    "tool:Grep": "Grep", "tool:Glob": "Glob", "invoke:any": "/speckit.*",
    "invoke:analyze": "/speckit.analyze"
  },
  "checks": ["workspace_trust", "session_exit_stderr", "stranded_background"]
}
```

## Rules

- `version` = 1; any other value refused (unknown future format).
- Unknown top-level or nested key refused.
- `name` equals the file stem; `[a-z][a-z0-9_]*`; not `default` (reserved as a route key).
- `provider` names a provider of the pinned `jido_harness` (Elixir side only; Python checks the
  string shape).
- `invocation` contains `{command}` exactly once.
- `models.accepted` non-empty, or `models.pattern` non-null (both allowed). `pattern` is matched
  whole (`fullmatch` / `\A…\z`) and uses only the regex subset both engines share (classes,
  quantifiers, alternation, no look-around, no backreferences).
- `models.defaults` covers `specify clarify plan tasks analyze implement converge describe
  auto_remediation init`, and no other key; each value satisfies the harness's own model rule.
- `approval` ∈ {`permission_responder`}.
- `checks` ⊆ {`workspace_trust`, `session_exit_stderr`, `stranded_background`}.
- `prompt_terms` MUST contain every placeholder used in `priv/prompts/*.md`
  (`prompt_terms_coverage_test`).

## Consumers (each reads fields, none branches on `name`)

| Field | Consumer |
|---|---|
| `provider` | `Harness.session/2` |
| `integration.*` | `TargetPreflight.verify/2`, `Worktree.create/2`, `Report.format_reason/1` |
| `invocation`, `prompt_terms` | `PhaseRequest`, `PromptText.render/2` |
| `models.*` | `HarnessRoute.model/3`, `RunDefaults`, `LiveConfig`, `ConfigLive`, `target_file.py`, `Cost` via `HarnessCatalog.model_id/2` |
| `approval`, `headless_disallowed` | `Harness.Permission.decide/2` |
| `credentials.*` | `HarnessReadiness.check/1`, `CredentialMask` |
| `tools.*` | `Harness.Events.tool_name/2` |
| `checks` | `WorkspaceTrust.settle/2`, `SessionExit.classify/2`, `PhaseResult.stranded_background/1` callers |
| `label` | Run Detail, Configuration, report, PR body |
