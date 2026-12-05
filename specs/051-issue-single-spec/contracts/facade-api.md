# Contract: Facade API (`Autonomous.run_spec/2`, `preview_single_spec/2`)

## `run_spec(description, opts)`

New option `:issue` — `String.t() | pos_integer()`: `42`, `"42"`, `"#42"` or the issue URL.

```elixir
@spec run_spec(String.t() | nil, keyword()) ::
        GenServer.on_start()
        | {:error, :empty_description}
        | {:error, {:issue, term()}}
        | {:error, {:preflight, list()}}
        | {:error, term()}
```

| Call | Result |
|---|---|
| `run_spec(nil, issue: 42)` | starts; slug from the issue title; seed = issue only |
| `run_spec("extra", issue: "#42")` | starts; seed = issue, then `## Operator notes` + `extra` |
| `run_spec("   ", [])` / `run_spec(nil, [])` | `{:error, :empty_description}` (unchanged) |
| `run_spec("text", [])` | unchanged behaviour (FR-016) |
| `run_spec(nil, issue: "abc")` | `{:error, {:issue, {:malformed, "abc"}}}` |
| other refusals | see data-model.md "Refusal reasons" |

Guarantees:

- Check order is research.md R4. Every refusal returns before taken-id gathering, worktree, branch,
  store record, Coordinator start or tracker start (SC-003).
- `:issue` is accepted only by `run_spec/2` and `preview_single_spec/2`. `run/1`, `resume/2`,
  `continue_run/1` never accept it: the link they use comes from the store.
- Test seams (options): `:issue_reader` — `(repo_slug, number) -> {:ok, Issue.t(), default_branch}
  | {:error, reason}`; `:pr_state` — `(pr_url) -> {:ok, :open | :closed | :merged} | {:error, reason}`;
  `:target_repo` — `%{host, owner, repo}` to skip the `git remote` read. Defaults are the real
  `IssueReader` functions. With `:runner`/`:executor` injected the seed is not written (as today).
- The started `%Feature{}` carries `issue: %Issue.Link{}`; `group: :ad_hoc`.

## `preview_single_spec(description, opts)`

Without `:issue`: unchanged — `{id, slug} | nil`.

With `:issue`:

```elixir
@spec preview_single_spec(String.t() | nil, keyword()) ::
        {String.t(), String.t()} | nil
        | {:ok, %{id: String.t(), slug: String.t(), issue: pos_integer()}}
        | {:error, {:issue, term()} | {:preflight, list()}}
```

Runs steps 2–9 of R4 (parse, remote match, credential, read, duplicate check, derivation) with no
side effect; returns the same `id`/`slug` a start at that instant would use (US3 scenario 2).

## `Report.format_reason/1`

One clause per reason in data-model.md. Each output names the cause and the remedy in one or two
lines, uses real identifiers (`:issue`, `pr_remote`, `continue_run/1`, `end_run/1`), and contains no
credential (detail passes through `CredentialMask`).
