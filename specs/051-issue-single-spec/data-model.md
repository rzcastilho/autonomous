# Data Model: Single-Spec Run from a GitHub Issue

## IssueRef (pure, transient)

What the operator typed, parsed. Never stored.

| Form | Parsed value |
|---|---|
| `42`, `#42`, ` #42 ` | `{:number, 42}` |
| `https://github.com/Owner/Repo/issues/42` (optional trailing `/`, query, fragment) | `{:url, %{host: "github.com", owner: "Owner", repo: "Repo"}, 42}` |
| `https://github.com/Owner/Repo/pull/42` | refused `{:pull_request, 42}` (no network) |
| anything else, `0`, more than 10 digits | refused `{:malformed, input}` |

Target repository (`RepoSlug`): `%{host, owner, repo}` parsed from `git remote get-url <pr_remote>`.
Match rule: `host`, `owner`, `repo` equal after downcase and removal of trailing `.git` / `/`;
scheme ignored. A `{:number, n}` reference always resolves to the target repository.

## Issue (snapshot, pure, transient)

Captured once at start by `IssueReader`; feeds the seed only. Not stored (the committed seed file is
the record of what was captured).

| Field | Type | Rule |
|---|---|---|
| `number` | `pos_integer()` | from API |
| `title` | `String.t()` | CR/LF collapsed to one space, trimmed |
| `body` | `String.t()` | `""` when null; capped at `Config.issue_body_max_bytes/0` on a UTF-8 boundary |
| `truncated_bytes` | `non_neg_integer()` | bytes dropped by the cap; `0` when not cut |
| `labels` | `[String.t()]` | names, API order, at most 100 |
| `state` | `:open` | only open issues get a snapshot; `CLOSED` is refused |
| `url` | `String.t()` | API `url` (canonical `https://<host>/<owner>/<repo>/issues/<n>`) |

## Issue.Link (persistent)

The stored subset. New field `Feature.issue :: Issue.Link.t() | nil` (default `nil`).

| Field | Type | Purpose |
|---|---|---|
| `number` | `pos_integer()` | PR reference, Run Detail, duplicate rule |
| `url` | `String.t()` | Run Detail link, seed source |
| `title` | `String.t()` | Run Detail |
| `default_branch` | `String.t()` | `Closes` vs `Refs` choice at publish (FR-014) |

Record form (`Issue.Link.to_record/1` / `from_record/1`): plain map with the same four keys.
`from_record(nil)` → `nil`.

### Lifecycle

```text
run_spec(:issue) ── read ──► Issue + default_branch ──► Issue.Link on %Feature{}
      │                                                        │
      │                                     Store.Writer.open_run/2 (speckit_feature_run.issue)
      ▼                                                        │
  seed file (snapshot + notes)                Recovery.to_feature/1 on resume / continue / restart
                                                               │
                                              pr_text/2 ──► Issue.pr_note(link, base)
                                              RunDetail ──► Web.IssueView.row/1
```

The link never changes after start: there is no re-read (spec edge case "issue edited after start").

## speckit_feature_run (store, schema v10)

Attribute appended last: `issue :: map() | nil`.

- v9 → v10 migration: plain append of `nil` to every row (`transform_table`).
- `nil` means "no issue" for both pre-051 rows and no-issue runs (FR-013, FR-016).
- Written by `Writer.open_run/2` and `Writer.add_features/2` from `feature.issue`; never updated
  afterwards.
- `Query` feature summaries gain `issue: map() | nil`.
- Export: key `"issue"` with `{"number","url","title","default_branch"}` only when non-nil, so a
  no-issue export is byte-identical.

## IssueGuard entry (pure input, transient)

`Query.issue_features(repo_id, number)` → list of:

| Field | Source |
|---|---|
| `run_id` | `speckit_feature_run.run_key` |
| `run_state` | `speckit_run.state` (`:in_flight | :parked | :completed | :superseded`) |
| `feature_id` | `speckit_feature_run.feature_id` |
| `status` | `speckit_feature_run.status` |
| `pr_url` | `speckit_feature_run.pr_url` |

Decision (`IssueGuard.blocking(entries, pr_state_fun)`), first match wins per entry:

1. `run_state in [:in_flight, :parked]` and `status in [:pending, :running, :awaiting_answers,
   :escalated, :halted]` → blocker.
2. `status == :done` and `pr_url` binary and `pr_state_fun.(pr_url) == {:ok, :open}` → blocker.
3. `pr_state_fun` returns `{:error, reason}` → refusal `{:unreadable, {:pr_state, reason}}`.
4. Otherwise (failed, never started, ended by supersession, run completed/superseded with a
   non-done status, done with closed/merged PR, done without PR) → not a blocker.

Result: `:ok` | `{:error, {:already_started, %{feature_id, run_id, status, pr_url}}}` |
`{:error, {:unreadable, {:pr_state, reason}}}`.

## Refusal reasons (tagged, all under `{:issue, _}` except the credential one)

| Reason | When | Rendered remedy (Report.format_reason/1) |
|---|---|---|
| `{:issue, {:malformed, input}}` | grammar fails | use `42`, `#42` or the issue URL |
| `{:issue, {:pull_request, n}}` | URL `/pull/n` or API `PullRequest` | name an issue, not a PR |
| `{:issue, {:other_repository, given, target}}` | URL repo ≠ remote repo | use an issue of `<target>` |
| `{:issue, {:unsupported_remote, url}}` | remote not a GitHub-style URL | set `pr_remote` to the GitHub remote |
| `{:issue, {:not_found, n}}` | API null | check the number in `<target>` |
| `{:issue, {:closed, n}}` | state `CLOSED` | reopen it or pick an open issue |
| `{:issue, {:unreadable, detail}}` | `gh` failure, timeout, bad JSON, PR-state read failure | detail (masked) + check `gh` login / network |
| `{:issue, {:already_started, info}}` | IssueGuard blocker | names feature, run, status; `continue_run/1`, `end_run/1` or merge/close the PR |
| `{:preflight, [{:publish_credential_missing, :pr, reason}]}` | no PR credential | existing text (unchanged) |

## Config

| Accessor | Env | Default | Validation |
|---|---|---|---|
| `Config.issue_body_max_bytes/0` | `AUTONOMOUS_ISSUE_BODY_MAX_BYTES` | `65_536` | positive integer, else boot refusal naming the variable |
| `Config.issue_read_timeout_ms/0` | `AUTONOMOUS_ISSUE_READ_TIMEOUT_MS` | `15_000` | positive integer, else boot refusal naming the variable |
