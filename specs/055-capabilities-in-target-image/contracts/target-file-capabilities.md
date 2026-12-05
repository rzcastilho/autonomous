# Contract: `[image.capabilities]` in `.autonomous.toml` and `target_file.py`

Extends `specs/052-target-file-start-refusal/contracts/` and the 053 schema. Schema
version stays `version = 1`. `IMAGE_KEYS` gains `capabilities`.

## Grammar

See [data-model.md § Capability declaration](../data-model.md#capability-declaration-autonomoustoml)
for the full table. Summary:

- `web`: `false` or `{ playwright = "<v>" }`. `<v>` must match `^\d+\.\d+\.\d+$`.
  `true`, an empty table, an extra key, a range (`^1.49`), a tag (`latest`) and a
  prerelease (`1.50.0-beta-1`) are violations.
- `desktop`, `android`, `docker`: TOML booleans only (`"yes"`, `1` are violations).
- Any other key under `image.capabilities` is a violation.

## Violation lines (exact reasons)

| Key | Reason |
|---|---|
| `image.capabilities` | `must be a table` |
| `image.capabilities.<x>` (unknown) | `unknown key` / `unknown table` |
| `image.capabilities.web` | `must be false or a table { playwright = "<MAJOR.MINOR.PATCH>" }` |
| `image.capabilities.web.playwright` | `is required` |
| `image.capabilities.web.playwright` | `must be an exact version MAJOR.MINOR.PATCH` |
| `image.capabilities.web.<x>` | `unknown key` |
| `image.capabilities.desktop` / `.android` / `.docker` | `must be a boolean` |
| `image.manager[n].env.<VAR>` | `<VAR> is set by image.capabilities.<name>` (only while that capability is on) |

The lines appear in the existing block, in document order, all of them in one run, closing
with `autonomous: nothing was started; fix .autonomous.toml and retry`, exit 2.

## `check --print-capabilities`

```text
target_file.py check --repo <abs> [--print-capabilities]
```

- Without the flag: byte-identical to 052/053 (stdout empty).
- With the flag and exit 0: stdout is exactly one line,
  `web=<v|0> desktop=<0|1> android=<0|1> docker=<0|1>\n`. The drift warnings stay on stderr.
- With the flag and exit 2: stdout is empty.

## Guarantees

- No file is written and no docker call is made (as 052).
- The recipe registry is loaded by path (`scripts/capabilities.py`) and works under
  `python3 -I`.
