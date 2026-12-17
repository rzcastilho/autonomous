# Bug Assessment: Login request hangs

- **Slug**: 014-login-timeout
- **Created**: 2026-12-17
- **Source**: pasted text
- **Verdict**: valid
- **Severity**: high

## Report (verbatim or summarized)

> Logging in with an expired session hangs for a minute, then shows a gateway error.

## Symptom

The login request hangs; it should fail fast and ask for credentials again.

## Reproduction

1. Log in with an expired session.
2. [NEEDS CLARIFICATION: which identity provider is configured?]

## Suspected Code Paths

- `auth/session.py:42` — `refresh/1` calls the token endpoint.

## Root Cause Hypothesis

`refresh/1` never passes a timeout to the token endpoint call. Confidence: high.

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

- [NEEDS CLARIFICATION: which identity provider is configured?]
- [NEEDS CLARIFICATION: does it happen for API tokens too?]
