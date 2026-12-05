# Research: Capabilities in the target image

All decisions below were taken from the code as it stands on `054` (`scripts/target_file.py`,
`scripts/target_image.py`, `scripts/autonomous`, `Dockerfile`, `compose.*.yaml`,
`lib/autonomous/declared_environment.ex`). No `NEEDS CLARIFICATION` is left open.

## R1 — Form of a capability recipe

**Decision**: one POSIX `sh` script per capability under `scripts/capabilities/`
(`web.sh`, `desktop.sh`, `android.sh`, `docker.sh`), plus a stdlib registry module
`scripts/capabilities.py`. The registry is the only place that knows, per capability:
the script, the parameter schema (`web`: `playwright`; the others: none), the variables
the recipe sets (name → value, emitted as `ENV` before the script runs), the fixed layer
order and the step label. The script runs as root in the target build, receives its
parameters as environment variables (`PLAYWRIGHT_VERSION`), and holds its own pins
(`DOCKER_VERSION`, `COMPOSE_VERSION`, `BUILDX_VERSION`, `ANDROID_*`, `NODE_MAJOR`), copied
from today's `Dockerfile` `ARG` defaults.

**Rationale**: a script file is reviewable and `shellcheck`-able like the existing
`Dockerfile` blocks it mirrors, and its bytes are a natural recipe digest (FR-010). The
registry keeps the schema, the variables and the order in one table that both
`target_file.py` (validation, one-setter rule) and `target_image.py` (generation, hash)
load, the same way `target_file.py` already loads `volumes.py` by path.

**Alternatives rejected**: Python string constants inside `target_image.py` (unreviewable
shell inside Python, and the hash would move with unrelated edits to the module);
Dockerfile fragments with `ARG` (the target build has a fixed argv with no `--build-arg`,
053 contract); reusing the base `Dockerfile` stages through `--target` (couples the target
image to the orchestrator build context, impossible on a published base).

**Pin drift guard**: a hermetic test asserts that every pin a recipe holds equals the
matching `ARG` default in `Dockerfile`, so "a recipe installs what the flag installs
today" (FR-005) cannot silently diverge.

## R2 — Image identity with capabilities

**Decision**:

- `[image.capabilities]` is removed from the `image` value that enters the hash. A new
  input key `capabilities` is added **only when at least one capability is on**:
  `[[name, params, recipe_digest], …]` in the fixed order. `params` is `{}` or
  `{"playwright": "<v>"}`.
- `recipe_digest = sha256(canonical({"script": sha256(script bytes), "env": recipe env}))`.
  Only recipes in use are read and hashed (FR-010).
- The generator version `G` stays `1`.
- A fifth category label, `dev.autonomous.target.capabilities`, holds
  `sha256(canonical(capabilities input or []))`. `describe_change` treats a missing label on
  an older image as the digest of `[]`, so the first build after the upgrade does not
  claim a capability change that did not happen. The category's display name is
  `capabilities`.

**Rationale**: SC-004 requires that a file with no capability table, or with every
capability explicitly `false`, keeps today's identity. Stripping the table and adding the
key only when something is on gives exactly that; bumping `G` would rebuild every target.
A recipe edit changes `recipe_digest`, hence the tag, only for targets that use it (FR-011,
SC-005).

**Alternatives rejected**: hashing the whole registry module (every target would rebuild
on any recipe edit, SC-005 fails); hashing the normalized declaration alone (a recipe
edit would not rebuild, FR-011 fails).

## R3 — Variables baked unconditionally into the base

**Finding**: today's `base` stage sets `PLAYWRIGHT_BROWSERS_PATH`,
`PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD`, `NODE_PATH`, `ANDROID_HOME`, `ANDROID_SDK_ROOT`,
`ANDROID_AVD_HOME` and the Android `PATH` suffix with plain `ENV`, whatever the flags.
A base built without flags therefore already holds the web and Android variables, so US1
scenario 2 and FR-007a ("absence is tested on a base built without capability flags")
cannot hold.

**Decision**: gate those `ENV` lines on the flags with flag-selected stages. Each of the
three env-carrying blocks becomes a pair of stages, `cap-web-0`/`cap-web-1`,
`cap-android-0`/`cap-android-1`, selected through global `ARG`s
(`FROM cap-web-${WITH_WEB} AS …`). The `-1` stage carries the `ENV` lines and the existing
install block unchanged; the `-0` stage is empty. The desktop and docker blocks set no
variable and stay `RUN if …` blocks. The flags, their install content and the published
flavor are unchanged (FR-024); a flagged base carries the same files and variables as
before.

**Rationale**: Docker has no conditional `ENV` and no `unset`. A target layer cannot remove
a base variable, and an empty value is still a variable. Stage selection by `ARG` is
standard BuildKit and the legacy builder both, needs no new tool, and keeps one Dockerfile.

**Alternatives rejected**: empty-valued variables through `${WITH_WEB:+…}` (the variable
is still present; Playwright and the Android tools read some of them); leaving the base as
it is and reading "absent" as "no target layer adds it" only (contradicts the clarified
US1 scenario 2 and FR-007a, which name the unflagged base explicitly).

**Impact**: `ci_bake_guard_test` and `image_runtime_check.sh` still see a flagged release
(`WITH_WEB|DESKTOP|DOCKER=1`), so its `browsers`/`display` checks keep passing. The
`dev`/`toolchain` chain is untouched.

## R4 — Runtime for the web recipe

**Decision**: the `web` recipe uses `npm` from the base. When `npm` is absent it first
installs Node.js from NodeSource at the recipe's `NODE_MAJOR` pin (equal to the
`Dockerfile` default, guarded by R1's test). It then runs what the flag runs:
`npm install -g playwright@$PLAYWRIGHT_VERSION`,
`playwright install --with-deps chromium firefox webkit` with
`PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=0` for that command only, `chmod -R a+rX` on the
browser path, then clears the npm cache and the apt lists. Variables:
`PLAYWRIGHT_BROWSERS_PATH=/opt/ms-playwright`, `PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1`,
`NODE_PATH=/usr/lib/node_modules`.

**Rationale**: today's base always has Node (the agent CLI's runtime). Slice
`002-minimal-base/003` may drop it. Installing Node only when it is missing keeps the
recipe correct on both bases. The base ID is already part of the hash, so a base change
already rebuilds the image.

**Alternatives rejected**: always installing Node (a second Node over the base one, and
`PATH` order decides which one runs); refusing when `npm` is missing (breaks `web` on the
minimal base that the next slices introduce).

## R5 — The other three recipes

- **desktop**: `apt-get install` of the exact package list of the `WITH_DESKTOP` block.
  No variable. The entrypoint's `AUTONOMOUS_DISPLAY`/`AUTONOMOUS_DISPLAY_VIEWER` logic does
  not change. Its refusal text ("needs an image built with --desktop") also names
  `image.capabilities.desktop = true`.
- **android**: the `WITH_ANDROID` block verbatim (JDK 17, cmdline tools, `sdkmanager`
  packages, AVD `autonomous`, `chmod -R a+rwX`). Variables: `ANDROID_HOME`,
  `ANDROID_SDK_ROOT`, `ANDROID_AVD_HOME`, and a `PATH` suffix with the three SDK dirs. The
  `PATH` suffix is emitted as `ENV PATH="${PATH}:…"`, after any manager `path` prefix,
  because capability layers come first. `scripts/android-emulator` is already copied into
  every base, so the recipe does not copy it again.
- **docker**: the `WITH_DOCKER` block verbatim (static `docker`, compose and buildx plugins,
  `/etc/autonomous/container-engine`). No variable. `DOCKER_HOST` and the Testcontainers
  variables stay compose-provided by `compose.engine.yaml`, as today.

The recipes are emitted in the fixed order `web`, `desktop`, `android`, `docker`, which is
the order of the base blocks. Each recipe is one `ENV` line (when it has variables)
followed by one `RUN` step labelled `capability: <name>`, or
`capability: web (playwright <v>)` for `web`. Recipes come right after the setup `RUN mkdir`
step and before `packages:` (FR-009).

## R6 — How the wrapper learns the declarations

**Decision**: `target_file.py check --repo R --print-capabilities`. On success (exit 0)
it prints one line on stdout:
`web=<version|0> desktop=<0|1> android=<0|1> docker=<0|1>`. Without the flag, `check`
behaves byte for byte as today (stdout stays empty). The wrapper's `target_file_check`
passes the flag and parses the four fields into `cap_web`, `cap_desktop`,
`cap_android` and `cap_docker`.

**Rationale**: the file is already parsed and validated in this call, so there is no
second parse and no second source of truth. A field grammar of `[0-9.]` and `0|1` needs no
shell quoting.

**Alternatives rejected**: a separate `capabilities` subcommand (a second Python start
and a second parse); reading from `target_image.py` (it runs after the identity lookup,
too late for the `--viewer` refusal and the engine pull of a published start).

## R7 — Start order and effective options

**Decision**: a new wrapper function, `capabilities_apply`, runs immediately after
`target_file_check` in `shell`, `console` and `release`. It runs before
`published_preflight` and `require_image`. In order:

1. `--viewer` without `cap_desktop=1` exits **2** with
   `--viewer needs image.capabilities.desktop = true in .autonomous.toml` and the closing
   line `nothing was started; fix .autonomous.toml and retry`. No docker call has run
   except the `compose version` probe (FR-018, SC-003).
2. `cap_docker=1` sets `with_docker=1`. When the flag was not given, it repeats the Compose
   ≥ 2.24.4 gate (exit 3, the message names `image.capabilities.docker`). It marks
   `engine_from_file=1`.
3. `cap_android=1`, when `--android` was not given, runs the existing `/dev/kvm` block:
   overlay plus `AUTONOMOUS_KVM_GID`, or the same warning and no overlay (FR-017). On a
   published start this is allowed. Exit 79 stays only for the `--android` flag.
4. The viewer overlay choice moves here from top level for the three start commands:
   `compose.desktop-viewer.yaml` when the effective docker is off, else
   `engine_overlay` adds `compose.engine-viewer.yaml` as today. Before this change, a
   file-driven docker could not otherwise switch the overlay.

Everything after it (`published_preflight` pulling the engine image when `with_docker=1`,
`engine_preconditions`, `engine_overlay`, `engine_up`, cleanup traps,
`wait_for_console` teardown) already keys on `with_docker`. It needs no change, so the
file path and the flag path converge on one sidecar (FR-014, FR-016).

**Rationale**: one decision point, placed where the spec puts it (after the file
validates, before any image build, container, network or volume). Reusing `with_docker`
gives the same refusals, exit codes 76/77/78, cleanup and advertisement
(`AUTONOMOUS_CONTAINER_ENGINE_REQUESTED` through `compose.engine.yaml`).

## R8 — Building a missing engine image (FR-014a)

**Decision**: a new subcommand,
`target_image.py engine --root <orchestrator root> --segment S --state-root T --uid U --gid G`.
It takes the same per-segment `build.lock`, re-checks `autonomous-engine:local` under the
lock, then runs the fixed argv
`docker build --progress=plain --target engine --build-arg UID=U --build-arg GID=G -t autonomous-engine:local -f <root>/Dockerfile <root>`.
It logs to the segment's `build.log` and prints `image    autonomous-engine:local building`
and `… built`. On failure it prints the 053 failure block with step `engine image` and
exits 84. The wrapper calls it from `engine_preconditions` when `engine_from_file=1`,
the start is not published, and the image is missing. With the flag alone, the exit-5
refusal stays (FR-016, "as today").

**Rationale**: it reuses the lock, the log, the step line, the failure block and the exit
code that operators already know from 053. `DOCKER_VERSION` is not passed: the
Dockerfile default is the single pin, as in `docker-bake.hcl`. The base image is not
rebuilt (FR-014a).

**Alternatives rejected**: `docker compose … build engine` from the wrapper (no lock, no
step line, no 84 block); refusing with exit 5 (rejected in clarification).

## R9 — One setter per variable (FR-008)

**Decision**: the registry exposes `variables_in_use(declarations)` → `{VAR: capability}`.

- `target_file.py`: a manager `env` entry whose name is in that map is a violation
  `<VAR> is set by image.capabilities.<name>`. It is collected with all other
  violations.
- `volumes.py`: the volume context JSON (`volumes_context` in the wrapper) gains
  `capability_vars` (`{VAR: name}`, `{}` when none). A volume `env` entry naming one is a
  violation with the same reason. `PLAYWRIGHT_BROWSERS_PATH` stays in
  `ALLOWED_IMAGE_OVERRIDES` while `web` is off. This keeps feature 041's relocation case
  for flagged bases.

## R10 — Declared environment delivery (FR-021–FR-023)

**Decision**: the JSON v1 object gains one key, always emitted by the producer:
`"capabilities": {"web": "<v>" | null, "desktop": bool, "android": bool, "docker": bool}`.
`version` stays `1`. A 054 decoder already ignores unknown keys. The 055 decoder treats an
absent `capabilities` as all off (FR-022). A present but malformed value is
`missing or malformed capabilities`, consistent with the other keys.

**Rationale**: an additive key in a format whose consumers ignore unknown keys is the
compatible path. A version bump would make every 054 console show "unavailable" for a
055 start.

## R11 — Constitution

**Finding**: Principle III (10.0.0) says that the sidecar is created "only [by] the
operator's explicit `--docker` option". With `docker = true` the target file creates it.
The file also now selects the agent container's `/dev/kvm` passthrough.

**Decision**: amend to **11.0.0 (MAJOR)**, the same class as 9.0.0 and 10.0.0, because it
loosens a MUST-level limit. Changes: (a) the sidecar is created by `--docker` or by
`docker = true` in `.autonomous.toml`. (b) A new limit (6): the file may switch on only
orchestrator-owned capability recipes. Their only start-time effects are the engine
sidecar (`docker`) and `/dev/kvm` passthrough (`android`). The file cannot name a device,
a privilege, a mount or a package that a recipe installs.

## R12 — Tests

- `target_file_py_test`: schema table (FR-001–FR-004, SC-007), `--print-capabilities`
  line, one-setter violations.
- `target_image_py_test`: hash table (SC-004 equality with and without an all-false
  table, recipe-in-use vs not-in-use digest), Dockerfile order (capabilities before
  `packages:`), `ENV` lines per recipe, step labels, `capabilities` category and the
  missing-label rule, declared JSON key, `engine` subcommand (lock, argv, 84 block).
- `capability_recipes_test` (new): registry ↔ script files, pins equal to the `Dockerfile`
  `ARG` defaults, and no recipe reads a variable that the file controls other than its
  parameters.
- `container_capabilities_cli_test` (new, `StubDocker`): viewer refusal with zero side
  effects, docker from the file (overlay, `engine_up`, cleanup, 76/77/78), a missing local
  engine image built through `target_image.py engine`, flag plus file gives one sidecar,
  android with and without a usable `/dev/kvm` (a stubbed device test), published plus
  android accepted, and commands that do not read the file (FR-026).
- `volumes_py_test`: `capability_vars` violation.
- `declared_environment_test` / `config_live` tests: capabilities rows, the none line,
  absent key gives none.
- `ci_bake_guard_test`: stage-selected `ENV` (R3).
- Real builds by hand: `scripts/container-smoke.sh capabilities` (three browsers at
  1.49.1, a container from a session, the viewer, the emulator with KVM, no capability
  content on an unflagged base).
