# Data Model: Bugfix Attempt Outcome Routing (072)

Store schema **v13 → v14** (`Store.Migrations`, one plain-append transform; every v13 row gets `nil`).
`nil` reads as "none": no outcome list, no re-fix in progress, no annotation (FR-007, FR-025).

## Attempt outcome (new, `speckit_feature_run.bugfix_outcomes`)

One entry per ended attempt **and** per re-fix (a re-fix does not end the attempt but is shown with it,
US2 AS5). Stored as a list in append order; `nil` on a pre-072 record reads as `[]`.

| Field | Type | Rule |
|---|---|---|
| `attempt` | pos_integer | the attempt the entry belongs to |
| `refix` | non_neg_integer | `0` for an attempt ending; `k ≥ 1` for the k-th re-fix of `attempt` |
| `route` | `:refix \| :reassess \| :exhausted` | what the boundary did |
| `cause` | cause term (below) | rendered only by `BugfixOutcome.cause_text/1` (FR-002) |
| `at` | `DateTime` (UTC) | boundary time |

Uniqueness: `{attempt, refix}`; a re-written boundary (retry after a store fault) replaces, never
duplicates (the writer dedupes on the key).

### Cause terms (`Bugfix.cause()`, extended)

| Term | Source row | Rendering (existing unless marked) |
|---|---|---|
| `{:rejected, reasons}` | 5 | `review rejected the assessment: <reasons>` |
| `{:reassess, deviations}` | 7 | `fix asked for a new assessment: <deviations>` |
| `{:test, result, unconfirmed}` | 11 (070) | `test result <result> (unconfirmed: <checks>)` |
| `{:test, result, unconfirmed, notes}` **new** | 11 | the 3-tuple text, then `; ` + each note: `fix-test not in this attempt's changes: <paths>`, `deferral refused: <check> (<why>)`, `re-fix bound spent` |
| `{:test_only, checks}` **new** | 10a | `test failure confined to the fix's own tests: <checks>` |

`notes` is a keyword list with keys `:not_owned` (paths), `:refused` (`[{check, refusal}]`),
`:refix_spent` (`true`, only when `max_refixes > 0` — a bound of 0 never records it); keys absent when empty. A 3-tuple from a v13 record renders unchanged.
`{:bugfix_exhausted, n, cause}` keeps its shape; `cause` may now be the 4-tuple.

## Re-fix count (new, `speckit_checkpoint.bugfix_refix`)

Non-negative integer, `nil` ≡ `0`. The re-fix of the current attempt in progress (`k` while re-fix `k`'s
`fix`/`test` run). Reset to `0` when a new attempt starts. A checkpoint `{phase: :fix, bugfix_attempt: n,
bugfix_refix: k}` resumes at the re-fix `fix` with `max_refixes − k` left. A drain writes nothing extra
(069): the checkpoint recorded at the re-fix boundary is what resumes.

## Test report reading (`BugReport.parse_test/1`, extended)

`verification` gains:

| Field | Type | Rule |
|---|---|---|
| `reassess` | `:yes \| :no \| :unknown` | `- **Reassess**:` field; absent/other ⇒ `:unknown` |
| `checks[].fix_tests` | `[String.t()]` | paths from `[fix-test: <path>]` in the row's Notes cell |
| `checks[].deferral` | `nil \| %{category, subject, reason} \| {:malformed, text}` | from `[deferred: …]` |
| `checks[].kind` | `:reproduction \| :new_tests \| :regression \| :other` | by the existing row-prefix rule |

`unconfirmed` is computed exactly as in 070 (unchanged; row 10 and row 11 keep their inputs).

## Deferred check (derived, not stored by itself)

`%{check, category, subject, reason, accepted?: boolean, refusal: nil | refusal}` where
`category ∈ [:ci, :production, :repeated_runs, :external_service, :environment]` and
`refusal ∈ [:unknown_category, :no_subject, {:declared_capability, cap}, {:project_dependency, file}]`.
Produced by `DeferralGuard.accept/3` (pure) at the edge, passed into `Bugfix.next/3` as signals.
`{:declared_capability, :docker}` is also the refusal for **every** `environment` deferral while `docker` is on
(FR-017), whatever its subject; it is checked before `Capability.match/2` and the dependency search.

## Verify-after-merge annotation (new, `speckit_feature_run.verify_after_merge`)

`nil` or `%{attempt: pos_integer, checks: [%{check, category, subject, reason}], at: DateTime}`.
Written only with the `{:done, {:verify_after_merge, _}}` boundary. A decoration on `:done`: the feature
status is `:done`, its terminal reason is `{:done, :verify_after_merge}` (FR-019, FR-020).

## Bugfix settings (run settings map; no schema change)

| Key (run option / record) | File key | Type | Default | Recorded when |
|---|---|---|---|---|
| `bugfix_max_attempts` | `run.bugfix.max_attempts` | 1–5 | 2 | (070, unchanged) |
| `bugfix_max_refixes` **new** | `run.bugfix.max_refixes` | 0–3 | 1 | run holds a bugfix feature |
| `bugfix_accept_deferred` **new** | `run.bugfix.accept_deferred` | boolean | `false` | run holds a bugfix feature |

Sources (`SettingSource`): `run option | file | default`, resume follows the record (059 precedence).
An out-of-range value is refused at start (`{:preflight, [{:invalid_bugfix_max_refixes, v}]}`,
`{:invalid_bugfix_accept_deferred, v}`), rendered by `Report.format_reason/1`.

## Agent state (`FeatureAgent`, not stored)

`resume_attempt` (pos_integer | nil) — the attempt the operator's guidance was given in (FR-022);
`bugfix_refix` threaded with `bugfix_attempt` in `step_opts` and in the `"phase.run"` params.

## State transitions (one attempt)

```
assess → review → fix → test ─ verified, confirmed ───────────────────────────→ done
                   ▲          ├ test-only, owned, refix_left>0 ─ archive → fix (k+1)   [10a]
                   └──────────┘
                              ├ accept_deferred, only accepted deferrals ─────→ done + annotation [10b]
                              └ otherwise ─ revert → assess (attempt+1) | exhausted   [11]
```

## Migration (v14)

`add_bugfix_routing_fields/0`: `transform_table(:speckit_feature_run, append, v14 attrs)` with
`[:bugfix_outcomes, :verify_after_merge]` appended (values `nil`), then
`transform_table(:speckit_checkpoint, append, v14 attrs)` with `:bugfix_refix` appended (`nil`).
Export (`Store.Export`) emits the three fields; an import of an older export reads them as absent.
