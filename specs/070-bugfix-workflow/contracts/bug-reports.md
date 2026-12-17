# Contract: bug report files (`Autonomous.BugReport`)

Source of the upstream formats: Spec Kit `extensions/bug/commands/speckit.bug.{assess,fix,test}.md`
(extension 1.0.2). `review.md` is ours (written by the review session from
`priv/prompts/bug_review.md`). `BugReport` is the only module that reads these formats.

Field lines are the upstream bullet form `- **Name**: value`. Matching is case-insensitive on the
value, and surrounding whitespace and trailing punctuation are trimmed. The parser returns
`:unfilled` when the outcome field is absent or still lists the alternatives (`valid | likely …`).

## assessment.md

| Field | Values | Parsed |
|---|---|---|
| `- **Verdict**:` | `valid` · `likely valid, needs reproduction` · `invalid` | `:valid` · `:needs_reproduction` · `:invalid` |
| `- **Severity**:` | `critical` · `high` · `medium` · `low` | atom (informational) |
| `[NEEDS CLARIFICATION: …]` | anywhere in the file | each marker's text → `open_questions` |
| `## Root Cause Hypothesis` / report text | — | for an invalid verdict, the first paragraph naming why → `invalid_reason` |

## review.md (ours)

```markdown
# Bug Review: <short title>

- **Slug**: <slug>
- **Decision**: approve | reject

## Reasons

<why; for reject, what the next assessment must address>
```

The reviewer reads `assessment.md` and the code it cites, and changes nothing else. It MUST reject
when: the root cause is not supported by the cited code; the remediation reaches beyond the
report; the change would weaken or remove an existing test (FR-011).

## fix.md

| Field | Values | Parsed |
|---|---|---|
| `- **Status**:` | `applied` · `partial` · `not-applied` | `:applied` · `:partial` · `:not_applied` |
| `## Deviations from Assessment` | free text | `deviations`; `reassess?` is true when the section is non-empty **and** matches `~r/re-?(run|assess)|speckit[.-]bug[.-]assess/i` (the upstream wording when the assessment was wrong) |

## test.md

| Field | Values | Parsed |
|---|---|---|
| `- **Result**:` | `verified` · `partial` · `failed` | atom |
| `## Checks Performed` table | rows `\| Check \| Command / Action \| Result \| Notes \|` | `checks` |

Confirmation (FR-013a): the rows whose `Check` cell starts with `Reproduction`,
`New / updated tests` and `Regression suite` (case-insensitive) must each exist with `Result`
`pass`. Each missing row, or each row whose result is `fail`, `skipped` or `not-run`, adds its
name to `unconfirmed`. The lint row is not required.

## needs-human.md (fixed environment)

`## NEEDS HUMAN` followed by one backtick-named bullet per missing dependency, the 063 format;
scanned by `NeedsHuman.Scan.missing_dependencies/2`.

## Fixtures

`test/fixtures/bug_reports/` holds one verbatim upstream example per outcome and each malformed
case (skeleton, missing field, unknown value, CRLF, BOM) for the parser tests. An opt-in
integration test records a real run's files into `docs/harness-contract.md` (bug extension
section).
