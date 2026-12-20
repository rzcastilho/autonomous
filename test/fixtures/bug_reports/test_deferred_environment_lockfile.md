# Bug Verification: Retry backoff is wrong

- **Slug**: 014-login-timeout
- **Tested**: 2026-12-19
- **Assessment**: ./assessment.md
- **Fix**: ./fix.md
- **Result**: partial
- **Reassess**: no

## Summary

See the checks below.

## Checks Performed

| Check | Command / Action | Result | Notes |
|-------|------------------|--------|-------|
| Reproduction (post-fix) | replayed the steps | pass | |
| New / updated tests | `make test-ci-config` | pass | |
| Regression suite | `pytest` | pass | 412 passed |
| Poetry resolver check | `poetry check` | not-run | [deferred: environment poetry: poetry is not installed] |

## Output Excerpts

    412 passed in 3.1s

## Residual Risks

- None known.

## Recommendation

See the checks.
