# Contract: declared environment — capabilities (additive to 054 v1)

Extends `specs/054-declared-environment-in-console/contracts/declared-environment.md` and
`configuration-group.md`. `version` stays `1`.

## Data

```json
{
  "version": 1,
  "tag": "autonomous-target-ledgerlite:0123456789abcdef",
  "apt": [],
  "managers": [],
  "setup_count": 0,
  "capabilities": {"web": "1.49.1", "desktop": false, "android": false, "docker": true}
}
```

| Key | Type | Source |
|---|---|---|
| `capabilities.web` | string `MAJOR.MINOR.PATCH` or `null` | `web.playwright`, `null` when off |
| `capabilities.desktop` / `.android` / `.docker` | boolean | the declaration, `false` when absent |

The producer (`target_image.py ensure --declared-out`) always emits the key. It never
emits a recipe's script text or pins.

## Decoder (`Autonomous.DeclaredEnvironment.parse/1`)

| Condition | Result |
|---|---|
| `capabilities` absent (pre-055 start) | `{:ok, de}` with `%Capabilities{}` (all off) — never an error (FR-022) |
| present, the four keys with the types above | decoded |
| present and anything else (non-object, missing key, wrong type, version string not matching) | `{:error, "missing or malformed capabilities"}` |
| extra keys inside `capabilities` | ignored |

## Configuration group markup

Inside the `{:rows, …}` branch, a new `dl.record-block-fields` entry follows
`setup steps`:

- `capabilities` → `dd[data-declared-env-capabilities]`:
  - one `div[data-declared-env-capability={name}]` per capability that is on, in the order
    web, desktop, android, docker. The name is in a `span.config-instance-id`. For `web` it
    is followed by ` playwright ` and the version in a `span.config-instance-id`;
  - with none on: the prose text `no capabilities declared`, and
    `data-declared-env-capabilities-none` on the `dd`.

Existing classes only. No new CSS rule, token, literal, inline style or `inspect/1`.
Every other group renders byte-identically (FR-023). The `{:unavailable, …}` branch is
unchanged.
