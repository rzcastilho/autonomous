# Contract: Operator surfaces

## Trigger view — Single-spec form

- New text input, label `issue` (the real option name), placeholder `42, #42 or issue URL`, shared
  input class and `--border-input` (G-input). Placed above the description.
- Description label gains "(optional when `issue` is set)" only while the issue field is non-blank.
- `phx-change`: `Web.IssueForm.validate(value)` — pure, no network (FR-017):
  - blank → no issue, no error;
  - malformed / pull URL → field error from `Report.format_reason/1`.
- Valid and changed reference → `start_async(:issue_preview, …)` calling
  `Autonomous.preview_single_spec(description, issue: ref)`. While pending, the preview line reads
  `reading issue #N…`. Result:
  - `{:ok, %{id, slug, issue: n}}` → preview `<id>-<slug>` (mono) and `#<n>` (mono) (FR-018);
  - `{:error, reason}` → `start_error`-style line with the formatted reason.
  - A result for a reference that is no longer the field value is dropped.
- Start: both fields blank → "Description is required" (unchanged text). Otherwise
  `run_spec(description_or_nil, opts ++ [issue: ref])`; `:issue` is omitted entirely when the field
  is blank, so the no-issue start passes the same options as today.
- Flash on success: `Feature started: Autonomous.run_spec/2 <id>-<slug> (issue #N)`; without an issue
  the flash is unchanged.

## Run Detail — feature block

- `Web.IssueView.row(feature_summary)` → `nil` | `%{number: "#42", title: ..., url: ...}`.
- Rendered only when non-nil, as a record row `issue`: `<a href={url}>#42</a>` (mono) followed by the
  title (sans, ellipsized). `data-issue` attribute on the row for tests.
- No issue → no row; markup byte-identical to today (FR-016, US4 scenario 2).

## Report / iex

- `Report.format_reason/1` clauses for every reason in data-model.md.
- `Report.format_status/1` unchanged.

## Design contract

No new token, colour, keyframe, breakpoint or inline style; `design_contract_test` must stay green.
