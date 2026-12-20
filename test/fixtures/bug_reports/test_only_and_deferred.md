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
| New / updated tests | `pytest tests/test_retry.py` | fail | asserts wrong backoff [fix-test: tests/test_retry.py] |
| Regression suite | `pytest` | pass | 412 passed |
| CI leg duration under 10 min | — | not-run | [deferred: ci: only observable on the CI runner] |

## Output Excerpts

    412 passed in 3.1s

## Residual Risks

- None known.

## Recommendation

See the checks.
