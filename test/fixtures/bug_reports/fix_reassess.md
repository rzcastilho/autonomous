# Bug Fix: Login request hangs

- **Slug**: 014-login-timeout
- **Fixed**: 2026-12-17
- **Assessment**: ./assessment.md
- **Status**: partial

## Summary

Added a timeout to the token call.

## Changes

| File | Change | Notes |
|------|--------|-------|
| `auth/session.py` | modified | timeout |
| `tests/test_session.py` | added test | |

## Tests Added or Updated

- `tests/test_session.py::test_refresh_timeout` — pins the fast failure

## Local Verification

- Commands run: `python -m pytest tests/test_session.py` → 4 passed

## Deviations from Assessment

The assessment was wrong: the hang is in the proxy, not in `refresh/1`. Re-run `/speckit-bug-assess` with this finding.

## Follow-ups

- None.
