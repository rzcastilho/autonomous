# Contract: the `init` request and prompt

## `PhaseRequest.build_init/1`

```elixir
@spec build_init(keyword()) :: Jido.Harness.RunRequest.t()
# opts: :cwd (worktree, required), :attempt (1 | 2), :fork (sha, attempt 2),
#       :feedback (string, attempt 2), :deadline_ms, :agent_root, :stderr_collector
```

- `model: Config.model_for(:init)` (default `"opus"`; never from the target file — FR-001a).
- `permission_mode`, `allowed_tools`, `disallowed_tools`: the shared `permissions/0` (039).
- `metadata`: the shared `session_metadata/1` (shell timeouts, agent-root env, `SessionPath`).
- No `:session_id` (fresh session each attempt; attempt 1 is not replayed — spec Assumption).
- No `max_turns`.

Prompt, attempt 1 — exactly, with nothing derived from the target (FR-007):

```
Prompts.load("init") <> "\n\n---\n" <> Prompts.load("init_schema") <> headless_rule()
```

Prompt, attempt 2 — attempt 1's prompt, then:

```
"\n\n---\n" <> Prompts.load("init_retry")   # names the fork placeholder {{FORK}} and {{FEEDBACK}}
```

with `{{FORK}}` replaced by the fork sha and `{{FEEDBACK}}` by the feedback text inside a fenced block. These
two substitutions are the only variable content of any `init` prompt.

The agent-root and container-engine notes are not appended (they apply to `:implement`/`:converge` only).

## `priv/prompts/init.md` (required statements, FR-006)

1. Task: write `.autonomous.toml` at the root of the current directory (a dedicated worktree of the target),
   and change nothing else; do not commit, switch branch or push.
2. Read the repository first: toolchain manager files (`mise.toml`, `.tool-versions`, `asdf`, `nvm`,
   `pyproject.toml`, `go.mod`, `Gemfile`, …), CI workflows, compose files, dependency manifests, container
   recipes (`Dockerfile`), and documentation.
3. State only what the repository states. Take an exact version from a repository file, never from a guess.
4. Prefer a manager's own files (`[[image.manager]] files = [...]`) over `[image] setup` steps.
5. Leave a key out when the repository gives no evidence for it; a minimal file (`version = 1`) is valid.
6. Never write a credential into the file; a private registry is declared without a token.
7. End the session with a closing message holding one `## <section>` per table written (and one for
   `version`), each naming the repository files that justify its values (FR-018).

## `priv/prompts/init_schema.md`

Every key `scripts/target_file.py` accepts, grouped by table (`version`, `[image]`: `apt`, `setup`,
`[[image.manager]]`: `name`, `install`, `run`, `files`, `path`, `env`; `[image.capabilities]`: `web`,
`desktop`, `android`, `docker`; `[[volume]]`; `[[registry]]`: `name`, `ecosystem`, `url`, `scope`; `[run]`:
`plan_stack`, `models.<phase>`, `analyze.*`, `clarify.*`, `limits.*`), with type, rule and one example.
Guarded by `init_schema_parity_test`: every name in `TOP_KEYS`, `IMAGE_KEYS`, `MANAGER_KEYS`,
`REGISTRY_KEYS`, `RUN_KEYS`, `RUN_ANALYZE`, `RUN_CLARIFY`, `RUN_LIMITS`, `RUN_PHASES` and
`capabilities.NAMES` appears in the schema text, and `init` does not appear among the routed phases.

## `priv/prompts/init_retry.md`

States: the previous attempt failed the check quoted below; the branch must end at commit `{{FORK}}` with
only `.autonomous.toml` changed (revert any other path; `git reset --mixed {{FORK}}` if a commit was made;
switch back to `autonomous-init` if the branch changed); fix the file; end again with the per-section
rationale. Then `{{FEEDBACK}}` in a fenced block.
