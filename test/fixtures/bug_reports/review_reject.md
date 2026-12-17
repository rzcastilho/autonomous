# Bug Review: Login request hangs

- **Slug**: 014-login-timeout
- **Decision**: reject

## Reasons

The root cause is not in the cited code: `refresh/1` already passes a timeout.

The next assessment must look at the proxy configuration.
