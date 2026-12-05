# Contract: registry tokens in sessions and records

## Session environment (FR-011)

- `config/runtime.exs` does not read, capture or delete `AUTONOMOUS_REGISTRY_TOKEN_*`.
- Every session (phase, implement chunk, auto-remediation, remediation, PR describe) inherits them
  from the VM OS env; `PhaseRequest` launch env and inline `--settings` are unchanged.
- With no registry the container env has no such variable, so every session env is byte-identical
  to 059 (FR-015).
- Publishing variables stay captured and deleted (048); `AUTONOMOUS_DECLARED_ENV` and
  `AUTONOMOUS_RUN_DEFAULTS` stay deleted.

Guard: `session_env_inheritance_test` gains: "a registry token in the VM env reaches every request
builder's inherited env unchanged" and "no request builder sets, filters or overrides a registry token".

## Mask (FR-012)

`Autonomous.RegistryTokens` (pure):

| Function | Contract |
|---|---|
| `prefix/0` | `"AUTONOMOUS_REGISTRY_TOKEN_"` |
| `variable/1` | `"internal-npm"` → `"AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM"` |
| `pairs/1` | env map → `[{var, value}]` for prefixed vars with value ≥ 8 chars |

`CredentialMask.pairs/0` = existing pairs ++ `RegistryTokens.pairs(System.get_env())`, then the
existing dedupe/sort. `pairs/1` (explicit `env_fun`) is unchanged. `mask/2` recurses into tuples.

Masked at:

| Surface | Edge |
|---|---|
| conversation file, `/live` | `ConversationRecorder` (existing; pairs read at open) |
| every store record | `Store.Writer`: one private helper behind every `Mnesia.write` (attempts, transcripts, escalations, terminal reasons incl. `session_died` excerpts, clarify rounds, checkpoints, park reasons) |
| console (Run Detail, Transcripts, Configuration) | reads the masked store / file; Configuration also masks URLs |
| issue reads, `Report` issue detail | existing `CredentialMask.pairs/0` callers, now including registries |

Format: `[masked:AUTONOMOUS_REGISTRY_TOKEN_<NAME>]`.
