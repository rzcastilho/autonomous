# Contract: declared environment — registries (additive to 054/055 v1)

`version` stays `1`.

## Data

```json
{
  "version": 1,
  "tag": "autonomous-target-ledgerlite:0123456789abcdef",
  "apt": [], "managers": [], "setup_count": 0,
  "capabilities": {"web": null, "desktop": false, "android": false, "docker": false},
  "registries": [
    {"name": "internal-npm", "ecosystem": "npm", "url": "https://npm.example.internal/"}
  ]
}
```

The producer emits `registries` only when the file declares ≥ 1 registry. It never emits `scope`, a
variable name or a value (FR-017).

## Decoder (`Autonomous.DeclaredEnvironment.parse/1`)

| Condition | Result |
|---|---|
| `registries` absent | `registries: []` |
| list of objects each with string `name`, `ecosystem`, `url` | decoded in order to `%Registry{}` |
| anything else | `{:error, "missing or malformed registries"}` |
| extra keys inside an entry | ignored |

## Configuration group markup

Inside the `{:rows, …}` branch, after `capabilities`, a `dl.record-block-fields` entry:

- `registries` → `dd[data-declared-env-registries]`:
  - one `div[data-declared-env-registry={name}]` per registry: name in `span.config-instance-id`,
    then ecosystem in `span.config-instance-id`, then the URL as text (masked through
    `CredentialMask.mask/2` like manager env values);
  - none: prose `no registries declared` and `data-declared-env-registries-none` on the `dd`.

Existing classes only; no new CSS rule, token, literal, inline style or `inspect/1`
(`design_contract_test`). No token, variable value or credential hint anywhere on the page (FR-013).
