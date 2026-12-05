# Contract: `[[registry]]` in `.autonomous.toml` and `target_file.py registries`

Extends specs/052 (validator), 058 (`[[volume]]`), 059 (`[run]`). `TOP_KEYS` gains `registry`.

## Grammar

```toml
[[registry]]
name = "internal-npm"          # ^[a-z0-9][a-z0-9-]*$, <= 63, unique
ecosystem = "npm"              # same grammar as name
url = "https://npm.example.internal/"   # http(s), host, no userinfo
scope = "@acme"                # optional, non-empty, single line
```

## Violations (`check`, `run-defaults`, `registries`: same block, same closing line)

| Key | Reason |
|---|---|
| `registry` | `must be an array of tables` |
| `registry[n].<other>` | `unknown key` (or `unknown table`) — covers `token`, `token_env` |
| `registry[n].name` | `is required` · `must be a string` · `must be a lowercase slug of at most 63 characters` · `<name> is declared more than once` (on the later entry) |
| `registry[n].ecosystem` | `is required` · `must be a string` · `must be a lowercase slug of at most 63 characters` |
| `registry[n].url` | `is required` · `must be a string` · `must be an absolute http or https URL with a host` · `must not carry credentials (user@ or user:pass@)` |
| `registry[n].scope` | `must be a string` · `must not be empty` · `must be a single line` |

The `url` reason never echoes the userinfo. With no `registry` key the validator output is
byte-identical to 059.

## Subcommand `registries`

```text
python3 scripts/target_file.py registries --repo <target> [--write-overlay <path>]
```

1. Parse + validate exactly like `check` (violations → stderr block, exit 2; no drift warnings, `check`
   already printed them).
2. For each registry in file order, read `AUTONOMOUS_REGISTRY_TOKEN_<NAME>` from the process env:
   unset/empty → `… is not set (registry <name>)`; length < 8 → `… is shorter than 8 characters
   (registry <name>)`.
3. Any problem → stderr:
   ```text
   autonomous: .autonomous.toml declares registries whose token is missing:
     AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM is not set (registry internal-npm)
     AUTONOMOUS_REGISTRY_TOKEN_MAVEN_CENTRAL is shorter than 8 characters (registry maven-central)
   autonomous: nothing was started; set the variables on the host and retry
   ```
   exit **85**. The value is never printed.
4. Success → stdout: one variable name per line, file order (empty when none), exit 0.
5. `--write-overlay <path>` (only after success, only when ≥ 1 registry): atomic write (temp + rename),
   file 0600, parent 0700:
   ```json
   {"services":{"dev":{"environment":{"AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM":null}},
                "console":{"environment":{"AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM":null}},
                "release":{"environment":{"AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM":null}}}}
   ```
   Names only; never a value; never the `engine` service.

Variables named `AUTONOMOUS_REGISTRY_TOKEN_*` for undeclared registries are not read.
