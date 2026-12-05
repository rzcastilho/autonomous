# Contract: missing-dependency escalation

Covers FR-010, FR-011, FR-012, FR-013 (orchestrator side). Prompt side: session-prompt.md.

## 1. Section format (written by a session)

```markdown
## NEEDS HUMAN

- `libpq-dev` — needed by psycopg's build step (tests in T014)
- `protoc` — code generation for api/
```

- Heading line-anchored, exactly as the clarify marker (`NeedsHuman.marker/0`).
- One bullet per dependency; the name in the first backtick span.
- Appended to **this feature's** `spec.md`. Any other file is never read.

## 2. Name parsing — `NeedsHuman.dependency_names/1` (pure)

Input: the block from `NeedsHuman.extract/1` (`nil` → `[]`).

1. Items = lines whose trimmed form starts with `- ` or `* `.
2. Name = first `` `…` `` span in the item if any; else the item text before the first ` — `,
   ` - ` or `:`; trimmed.
3. Drop empty names; deduplicate keeping first occurrence; keep the first 20; cut each to 100
   characters.
4. No item → `[]`. Never raises.

| Block | Result |
|-------|--------|
| ``- `libpq-dev` — headers`` | `["libpq-dev"]` |
| `- protoc: codegen` | `["protoc"]` |
| ``- `a`\n- `a`\n- `b` `` | `["a", "b"]` |
| `The build needs Postgres headers.` | `[]` |
| 25 bullets | first 20 names |

## 3. Scan — `NeedsHuman.Scan.missing_dependencies(worktree, feature)`

Edge function (file read). Returns:

- `nil` — no worktree path, spec dir not resolvable, file unreadable, or no marker;
- `[String.t()]` — marker present; `dependency_names(extract(content))`.

The scan does not tell a dependency section from a leftover clarify section: any unresolved
`## NEEDS HUMAN` after an implement, converge or remediation session escalates, and the reason
carries whatever bullets parse (possibly `[]`).

`RunFeaturePhase`'s clarify gate uses `missing_dependencies(...) != nil` in place of the private
`spec_has_needs_human?/2`; clarify behaviour is byte-identical.

## 4. Classification order per site

```
branch drift → session died → missing dependencies → background wait → incomplete session → phase gate
```

| Site | Phases | Hit result |
|------|--------|-----------|
| `RunFeaturePhase.classify/4` | `:implement` (scope `nil`, `:whole_list`, task-phase, sweep), `:converge` | `{outcome_of(r), %{missing_dependencies: names}}` |
| `RunRemediation.classify/2` | `:remediation` | `{outcome_of(r), %{missing_dependencies: names}}` |
| `RunAutoRemediation.classify/2` | `:auto_remediation` | `{outcome_of(r), %{missing_dependencies: names}}` |

Other phases never scan after their session (clarify keeps its own gate).

## 5. Decisions

| Decider | Input | Output |
|---------|-------|--------|
| `Pipeline.next/3` | `phase in [:implement, :converge]`, any outcome, `%{missing_dependencies: n}` | `{:escalated, {:needs_human, {:missing_dependencies, n}}}` |
| `Chunking.next/2` row M (after D, before B) | `%{missing_dependencies: n}` | `{:escalated, {:needs_human, {:missing_dependencies, n}}, state}` |
| `ChunkRunner` | that decision | agent patched `terminal_reason: {:escalated, reason}`, no further chunk |
| `AnalyzeRunner` | remediation session signal | agent patched `terminal_reason: {:escalated, reason}`, `analyze_attempt_recorded?: true`; analyze is not re-run |
| `FeatureRunner` pre-phase remediation | remediation session signal | feature ends `{:escalated, reason}` (not `:remediation_failed`); target phase does not run |
| `FeatureRunner.terminal_override/1` | `terminal_reason: {:escalated, _} = t` | `t` |
| `PhaseStep.retry_reason/1` | signals with `:missing_dependencies` | `nil` (no retry) |

After the transition: existing `:escalated` handling — worktree kept, checkpoint at the phase,
escalation recorded, backlog run parks with `stopped_by` = the feature (FR-012), ad-hoc run
behaves as for any other non-done terminal.

## 6. Rendering

`Report.format_reason/1`:

```text
{:needs_human, {:missing_dependencies, ["libpq-dev", "protoc"]}}  →  needs human — missing dependencies: libpq-dev, protoc
{:needs_human, {:missing_dependencies, []}}                       →  needs human — see ## NEEDS HUMAN in spec.md
```

Used by the run report, `print_status/0`, Transcripts and Run Detail (`format_legacy_reason/1`
gains a clause routing this shape to `Report.format_reason/1`). `Recovery.Report` is not touched:
it labels reconcile results only.

## 7. Continue

No new route. `continue_run/1` / `resume/2` resume at the checkpointed phase. The first
implement, converge or remediation session after the resume follows the prompt rule
(session-prompt.md §2); a checkpoint phase without the note (e.g. `:analyze`) leaves the section
in place until then. The orchestrator never writes `spec.md`. A
section still present after the resumed session ⇒ same escalation, same names.
