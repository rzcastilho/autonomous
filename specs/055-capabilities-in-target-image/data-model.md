# Data model: Capabilities in the target image

No store change (schema stays v10). Every entity below is a file shape, a script value or
a pure Elixir struct.

## Capability declaration (`.autonomous.toml`)

```toml
[image.capabilities]
web = { playwright = "1.49.1" }   # or false
desktop = true
android = false
docker = true
```

| Key | Allowed value | Default | Violation (key named) |
|---|---|---|---|
| `image.capabilities` | table | absent = all off | `must be a table` |
| `…web` | `false` \| table with exactly `playwright` | off | `must be false or a table { playwright = "<MAJOR.MINOR.PATCH>" }` (also for `true`) |
| `…web.playwright` | string matching `^\d+\.\d+\.\d+$` | required in a `web` table | `is required` / `must be an exact version MAJOR.MINOR.PATCH` |
| `…web.<other>` | — | — | `unknown key` |
| `…desktop`, `…android`, `…docker` | boolean | `false` | `must be a boolean` |
| `…<other>` | — | — | `unknown key` / `unknown table` |

Rules: violations are collected with every other violation of the file, in one block,
exit 2 (FR-004, SC-007). `true` for `web` is a type violation (there is no default
version).

**Effective declaration** (internal, after validation): an ordered map
`{web: "<v>" | None, desktop: bool, android: bool, docker: bool}`. "In use" means
`web` is not `None` or the boolean is `true`.

## Capability recipe (`scripts/capabilities.py` + `scripts/capabilities/<name>.sh`)

| Field | `web` | `desktop` | `android` | `docker` |
|---|---|---|---|---|
| order | 1 | 2 | 3 | 4 |
| script | `web.sh` | `desktop.sh` | `android.sh` | `docker.sh` |
| params (→ script env) | `playwright` → `PLAYWRIGHT_VERSION` | — | — | — |
| variables (image `ENV`) | `PLAYWRIGHT_BROWSERS_PATH=/opt/ms-playwright`, `PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1`, `NODE_PATH=/usr/lib/node_modules` | — | `ANDROID_HOME=/opt/android`, `ANDROID_SDK_ROOT=/opt/android`, `ANDROID_AVD_HOME=/opt/android/avd`, `PATH` suffix `/opt/android/cmdline-tools/latest/bin:/opt/android/platform-tools:/opt/android/emulator` | — |
| step label | `capability: web (playwright <v>)` | `capability: desktop` | `capability: android` | `capability: docker` |
| start effect | — | allows `--viewer` | `/dev/kvm` passthrough when usable | engine sidecar |
| pins (in script) | `NODE_MAJOR` | — | `ANDROID_CMDLINE_TOOLS`, `ANDROID_SYSTEM_IMAGE`, `ANDROID_PLATFORM` | `DOCKER_VERSION`, `COMPOSE_VERSION`, `BUILDX_VERSION` |

Invariants: every pin equals the `Dockerfile` `ARG` default of the same name (guard test).
No two recipes set the same variable. `PATH` counts as a suffix of the image path, not as
a variable a recipe owns for the one-setter rule (`PATH` is already reserved).
A recipe reads only its declared params. The file has no way to pass anything else.

**Recipe digest**: `sha256(canonical({"script": sha256(<script bytes>), "env": <variables
as [[name, value], …] in table order, PATH suffix as ["PATH+", "<dirs>"]>}))`.

**Variables in use**: `{VAR: name}` over the recipes in use, without `PATH`. This map
feeds the one-setter rule in `target_file.py` (manager `env`) and in `volumes.py`
(volume `env`, through the context key `capability_vars`).

## Plan inputs (`target_image.py`, extends 053)

```text
inputs = {
  "generator": 1,                       # unchanged
  "base": <base image ID>,
  "image": <[image] table without "capabilities">,
  "files": [[manager, rel, sha256], …],
  "capabilities": [[name, params, recipe_digest], …]   # key present only when ≥1 in use
}
tag = autonomous-target-<segment>:<sha256(canonical(inputs))[:16]>
```

Categories (labels `dev.autonomous.target.<key>`): `base`, `packages`, `managers`,
`setup`, **`capabilities`** = `sha256(canonical(<capabilities list or []>))`. A previous image
without the `capabilities` label compares as the digest of `[]`. Display order of the
`changed:` line: `base, capabilities, packages, manager files, setup`.

## Generated Dockerfile order (extends 053 contract)

```text
FROM <base>
USER root
LABEL …
RUN mkdir -p /opt/autonomous/home /opt/autonomous/target
# per recipe in use, in order:
ENV <recipe variables>            (not a step; omitted when none; PATH suffix as ENV PATH="${PATH}:…")
RUN <recipe script, params as env>   label: capability: …
RUN apt-get …                         label: packages: …   (when apt)
… managers, setup, ENV AUTONOMOUS_TARGET_PATH …, permissions, agent CLI check, USER, WORKDIR (unchanged)
```

## Capabilities line (wrapper ↔ `target_file.py`)

`target_file.py check --repo R --print-capabilities` prints on stdout, only on exit 0:

```text
web=<MAJOR.MINOR.PATCH|0> desktop=<0|1> android=<0|1> docker=<0|1>
```

Wrapper variables: `cap_web`, `cap_desktop`, `cap_android`, `cap_docker`, plus
`engine_from_file` (1 when `cap_docker=1`).

## Declared environment v1, additive key (extends 054 contract)

```json
"capabilities": {"web": "1.49.1", "desktop": false, "android": false, "docker": true}
```

`web` is a string or `null`. The other three are booleans. The producer always emits the
key. Decoder: key absent → all off. Present but not that shape → error
`missing or malformed capabilities`.

## Elixir (`Autonomous.DeclaredEnvironment`, `Web.DeclaredEnvironmentView`)

```elixir
defmodule Autonomous.DeclaredEnvironment.Capabilities do
  @type t :: %__MODULE__{web: String.t() | nil, desktop: boolean(), android: boolean(), docker: boolean()}
  defstruct web: nil, desktop: false, android: false, docker: false
end
# DeclaredEnvironment gains field `capabilities: Capabilities.t()` (default %Capabilities{}).
```

View state `{:rows, %{…, capabilities: [cap_row()]}}` where
`cap_row :: %{name: String.t(), detail: String.t() | nil}`, in the order web, desktop,
android, docker, with only the capabilities that are on. `detail` is `"playwright <v>"`
for `web` and `nil` for the others. An empty list renders the "none declared" line.
