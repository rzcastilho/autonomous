# Bug Assessment: Login request hangs

- **Slug**: 014-login-timeout
- **Created**: 2026-12-17
- **Source**: pasted text
- **Verdict**: invalid
- **Severity**: low

## Report (verbatim or summarized)

> Logging in with an expired session hangs for a minute, then shows a gateway error.

## Symptom

The login request hangs; it should fail fast and ask for credentials again.

## Reproduction

1. Log in with an expired session.
2. Submit the form.
3. The request hangs until the proxy gives up.

## Suspected Code Paths

- `auth/session.py:42` — `refresh/1` calls the token endpoint.

## Root Cause Hypothesis

This is documented behaviour: the session page says an expired session waits for the proxy before redirecting. Confidence: high.

## Proposed Remediation

**Preferred**: pass a five second timeout to the token call and treat a timeout as an expired session.

**Files likely to change**:
- `auth/session.py`
- `tests/test_session.py`

**Tests to add or update**:
- a refresh that times out returns the login page

## Risks & Considerations

- A slow token endpoint now logs users out.

## Open Questions

None.
