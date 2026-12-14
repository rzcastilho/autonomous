# Contract: declared-capability annotation on a missing-dependency escalation

Covers FR-009, FR-009a, FR-010, FR-012, SC-002, SC-004, SC-005.

## 1. Classification (edge, once)

`NeedsHuman.Scan.classify(worktree, feature, caps)`:

- `nil` — no marker / no readable spec of this feature (as `missing_dependencies/2`).
- `%{missing_dependencies: names}` — no listed name matches a capability that is on (or `caps` is `nil`).
- `%{missing_dependencies: names, declared_capabilities: pairs}` — `pairs = [{name, cap}]`, non-empty,
  in `names` order.

Callers: `RunFeaturePhase.classify_after_drift/4` (`:implement`, `:converge`), `RunRemediation`,
`RunAutoRemediation`, each passing `Capability.declared/0`. Gate order unchanged (after branch drift and
session death, ahead of background-wait / incomplete-session).

## 2. Matching (pure, `Capability.match/2`)

Normalise: trim, downcase, strip one trailing `@<digits.…>` (index 0 `@` kept). Exact membership in the
alias list of a capability that is **on**. `web` with a stripped version matches only if it equals the
declared version.

| capability | aliases (lowercase, exact) |
|-----------|---------|
| `web` | `playwright`, `@playwright/test`, `playwright-core`, `playwright browsers`, `ms-playwright`, `chromium`, `chrome`, `google-chrome`, `firefox`, `webkit`, `browsers`, `playwright_browsers_path` |
| `desktop` | `xvfb`, `xvfb-run`, `x11`, `x server`, `virtual display`, `display`, `novnc`, `x11vnc`, `vnc`, `xdotool` |
| `android` | `android`, `android sdk`, `android-sdk`, `android_home`, `android_sdk_root`, `adb`, `emulator`, `android emulator`, `sdkmanager`, `avdmanager`, `platform-tools`, `cmdline-tools` |
| `docker` | `docker`, `docker compose`, `docker-compose`, `compose`, `docker buildx`, `buildx`, `docker engine`, `container engine`, `dockerd`, `docker_host` |

Changing this list is a contract change (this file + `docs/runbook.md` + test).

## 3. Reason term

`NeedsHuman.missing_dependencies_reason(signals)`:

- no `:declared_capabilities` key → `{:needs_human, {:missing_dependencies, names}}` (063, byte-identical);
- otherwise → `{:needs_human, {:missing_dependencies, names, [declared_capabilities: pairs]}}`.

Used by `Pipeline.next/3`, `Chunking.next/2` row M, `AnalyzeRunner`, `FeatureRunner.remediation_terminal/1`.
`ChunkRunner` copies `:declared_capabilities` alongside `:missing_dependencies` into the chunk signals.
`PhaseStep.retry_reason/1` unchanged (keys on `:missing_dependencies` ⇒ never retried).
Stored in the existing reason fields; no migration; `Export.safe_term/1` and `CredentialMask` already
handle the term.

## 4. Rendering (read-only on the saved term)

- `Report.format_reason/1`, 3-tuple:
  `needs human — missing dependencies: playwright, ffmpeg (declared capability: playwright → web)`;
  several pairs joined by `, `. 2-tuple clauses untouched (FR-010).
- `RunDetailLive.format_legacy_reason/1` delegates the 3-tuple to `Report`.
- `EscalationsLive`: for a 3-tuple divert reason, the reason line (`[data-divert-reason]`) and the
  checkpoint `reason` cell render `Web.DeclaredCapabilityView.reason_line/1`: the 063 string for the
  names only, `needs human — missing dependencies: playwright, ffmpeg` (i.e. `Report.format_reason/1` of
  the 2-tuple projection) — never the raw keyword list. Under it, a line `[data-declared-capabilities]`
  with one mono item per pair: `<name> → image.capabilities.<cap>` and the sans text "declared in this
  image — check where the image puts it before changing `.autonomous.toml`". The annotation is shown
  once, on that line only. Built by pure `Web.DeclaredCapabilityView`: `items/1` (`[]` for any other
  reason ⇒ no element) and `reason_line/1` (`nil` for any other reason ⇒ the existing `format_value/1`
  rendering, so every 2-tuple and non-067 reason renders byte-identically). `G-inspect`,
  design-contract guard stay green; no new token.
- No surface recomputes from `DeclaredEnvironment.current/0` (FR-009a; test: change app env after
  escalation, render unchanged).

## 5. Guarantees (tested)

- `web` on, block `- \`playwright\` — e2e` ⇒ 3-tuple with `[{"playwright", :web}]`; escalated, not
  retried, backlog parks (`Pipeline`, `Chunking`, `AnalyzeRunner`, `FeatureRunner` cases).
- Mixed names ⇒ annotation only the matching ones.
- `web` off / `caps` nil / no alias ⇒ the 063 2-tuple, `Report` string identical to 063's tests.
- `playwright@1.66.0` with `web = 1.65.2` ⇒ no annotation.
- Every existing 063 test passes unchanged (SC-004).
