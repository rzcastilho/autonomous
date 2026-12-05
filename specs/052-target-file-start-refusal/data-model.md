# Data Model: Target file and start refusal

Nothing is persisted. No Mnesia change (schema stays v10). The entities below
exist only during one wrapper start.

## Target file

`<target>/.autonomous.toml`, read from the `--target` working tree.

| Field | Type | Rule |
|---|---|---|
| `version` | integer | Required. Exactly `1` (not `"1"`, `1.0`, `true`). |
| `image` | table | Optional. Only key besides `version`. |

Any other top-level key or table — including `capabilities`, `volume`,
`registry`, `run`, and credential-like names — is a violation "unknown".

## Image declaration (`[image]`)

| Field | Type | Rule |
|---|---|---|
| `apt` | list of strings | Optional. Each matches the `--apt` grammar (research R7). |
| `setup` | list of strings | Optional. Ordered single-line, non-empty commands (an empty or whitespace-only entry is a violation). |
| `manager` | array of tables | Optional. Zero or more manager entries. |

Other keys → unknown.

## Manager entry (`[[image.manager]]`)

| Field | Type | Required | Rule |
|---|---|---|---|
| `name` | string | yes | `^[a-z0-9][a-z0-9-]*$`, ≤ 63 chars, unique across entries. |
| `install` | list of strings | yes | Single-line, non-empty commands. |
| `run` | list of strings | yes | Single-line, non-empty commands. |
| `files` | list of strings | no | Repo-relative, normalized, no drive prefix, no backslash, inside the repo after symlink resolution, regular file present in the checkout. |
| `path` | list of strings | no | Absolute, normalized directories (`volumes.path_problem`). |
| `env` | table of strings | no | Names: `VAR_RE`, not reserved (`volumes.reserved_reason`). Values: literal strings without NUL/CR/LF, never expanded from the host environment. One variable set by at most one entry. |

Other keys → unknown. No field pairs a tool with a version; the orchestrator
knows no manager by name.

## Violation

| Field | Meaning |
|---|---|
| `key` | Dotted path with 1-based indexes (`image.manager[2].files[1]`), or none for a parse error. |
| `reason` | Cause, never echoing a value of an unknown key. |

Identity for de-duplication: (`key`, `reason`). Any violation → exit 2.

## Drift warning

One per file (the target file, then each distinct manager `files` entry)
that is untracked or differs from `HEAD`. Emitted only for a valid file.
Never changes the exit code.

## Start outcome

```text
missing file ─────────────▶ exit 83, nothing created
present ─▶ check ─▶ violations ─▶ exit 2, nothing created
                └─▶ valid ─▶ warnings (0..n) ─▶ start continues (unchanged behaviour)
```
