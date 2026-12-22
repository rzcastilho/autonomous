# Containerized runtime

Feature 031. A Docker container is the only supported way to *operate* the
orchestrator; `mix compile` and `mix test` still run on the host. Entry point:
`scripts/autonomous` (contract: `specs/031-containerized-runtime/contracts/wrapper-cli.md`).
Day-to-day flow is in [runbook.md](runbook.md); this page holds the details behind it.

## State, identity and the same-path rule

- **One instance per target.** Node name, store directory, lock and cookie are derived
  from the target's `RepoIdentity` in `Autonomous.Instance` (never in shell) and live under
  `~/.autonomous/instances/<segment>/`. Same target ⇒ same identity across stop, remove,
  recreate and image rebuild.
- **Publishing credentials (feature 048).** The wrapper resolves the host SSH agent socket on
  every start (Docker Desktop: `/run/host-services/ssh-auth.sock`) and mounts it at
  `/run/autonomous/ssh-agent.sock` via `compose.ssh-agent.yaml`; it mounts the host gh config dir
  read-only at `/run/autonomous/gh` via `compose.gh-login.yaml` (skipped when absent or without
  `hosts.yml`). Both overlays apply to `dev|console|release` only, never the engine sidecar; no key
  file or `~/.ssh` is mounted. `--no-ssh-agent` skips both. GitHub host keys are pinned in
  `scripts/ssh/github_known_hosts` (`StrictHostKeyChecking yes`, `BatchMode yes`). The entrypoint
  prints one `publishing: ssh-agent=… keys=… github-host-key=pinned gh-login=… GH_TOKEN=…` line and
  dies when the socket exists but is unusable (names socket owner/mode vs container uid). A
  keyring-only host gh login cannot be mounted: use `GH_TOKEN`. Sessions never inherit these
  credentials (captured and removed at VM boot). Residual exposure: the agent can sign while it is
  mounted, and the orchestrator process can read the gh token.
- **Same-path mounts.** The target repository and `~/.autonomous` are mounted at the *same
  absolute path* inside and outside the container. `git worktree` records absolute paths;
  with the same path on both sides, `git -C <target> worktree list` is valid from the host
  and from the container. Do not move the target or the state root while an instance holds
  worktrees.
- **Fixed host name.** Every service sets `hostname: autonomous`, the host part of the
  Erlang node name. `Instance.verify!/0` refuses an ad hoc `--sname` (or a VM that is not
  distributed) before Mnesia opens.
- **Second instance refused.** The entrypoint takes `flock -n` on `instance.lock`; the VM
  inherits the descriptor, so the kernel holds the lock exactly as long as the VM lives (a
  crash or `docker rm -f` releases it). A second instance for the same target exits **75**
  naming the live one (`<project>/<service> since <started_at>`, read from `instance.json`).
  `instance.json` is informational; the kernel lock is authoritative.
- **`flock` limit.** `flock` is only reliable on a local filesystem. Keep `~/.autonomous` on
  a local disk; on NFS/SMB/FUSE mounts the lock may not exclude a second instance.
  Local-disk Docker bind mounts (the default) are fine.

## Agent login (`--with-login`)

`--with-login` mounts the host `~/.claude` directory read-write (the CLI
refreshes its own login) and the host `~/.claude.json` **read-only at a seed
path**, `/home/autonomous/.claude.host.json` (feature 034). At start the
entrypoint validates the seed as a JSON object (up to 5 tries, 200 ms apart, to
ride out a host CLI mid-write) and copies it atomically into a container-private
`~/.claude.json` (mode 600). Sessions read only that copy, so a host process
writing its own config can never tear what a session reads, and container writes
never reach the host.

- Login or project-trust changes made on the host **after** the container
  started are not seen; restart the container to re-seed.
- A seed that is still not valid JSON after the retries stops the start with
  `host CLI config <seed path> is not valid JSON: <parser message>` (non-zero exit).
- If `~/.claude.json` is itself a mount (an old compose override), the start
  fails naming the stale mount; remove it and use `--with-login`.
- Token-only runs (`ANTHROPIC_API_KEY` / `CLAUDE_CODE_OAUTH_TOKEN`) are unchanged.

## Workspace trust (036)

The `claude` CLI ignores a repo's committed `permissions.allow` /
`permissions.additionalDirectories` until the workspace is *trusted*
(`projects["<path>"].hasTrustDialogAccepted` in `~/.claude.json`). A fresh container has
no such record, so the target's committed settings were silently dropped. The entrypoint now runs
a `trust_workspaces` step (also `container-entrypoint.sh trust-config`) after config
seeding that merges **exactly two** records into the container-private `~/.claude.json`:

- `$AUTONOMOUS_REPO` (realpath) — load-bearing: a worktree's project key resolves to the
  main repo, so this one record covers every `feature/NNN-slug` worktree.
- `$AUTONOMOUS_WORKTREE_ROOT` (realpath; the sixth identity variable, derived by
  `Layout.worktree_root/2`) — bounded and forward-compatible.

The step is atomic (`O_EXCL` temp file, `fsync`, `rename`, mode `0600`), idempotent (no
write when both records exist), preserves every other key, refuses a config that is not a
JSON object (startup stops, file untouched), and never touches the host's
`~/.claude.json`. Login-seeded trust records are carried over untouched. No ancestor
directory, `$HOME` or `/workspace` is ever trusted.

Backstop: a session that still reports an untrusted workspace (the CLI's stderr line,
parsed by `WorkspaceTrust`) logs a warning and the phase continues — on host and
container alike. Since 039 this is warn-only for every run; the
`{:untrusted_workspace, phase, obs}` failure gate and the `us-trust-hook` smoke check
(which exercised the hook removed in 039) are gone. Check the trust step itself with
`scripts/container-smoke.sh trust`.

## Target file and start refusal (052)

`shell`, `console` and `release` read one file from the `--target` checkout: `.autonomous.toml`
(`version = 1`). Start sequence for `console` and `release`: options/grammar (2, 79) → Compose
v2 (3) → `resolve_target` (2, 4) → `release --published` only: root host (80) → **target-file
check** (83, 2, 85) → `capabilities_apply` (2) → `docker pull` + label check (81, 82, 80) or
`require_image` (5) → instance identity → host `volumes.toml` refusal (2) → live check (75) →
target image (84) → `registries_apply` → live check again (75) → engine preconditions (5, 84) →
volumes → port (76) → engine up (77, 78) → `compose up`. `shell` follows the same order without
the live checks. Nothing before the pull makes a `docker` call beyond the read-only `compose version` and
`info`; a refusal leaves no image, container, network, volume or store record.

| Exit | Meaning | Do |
|---|---|---|
| 83 | Target checkout has no `.autonomous.toml` | Create it (`scripts/autonomous init --target <repo>`) and commit it |
| 2 | File invalid (every violation listed, then `nothing was started; fix .autonomous.toml and retry`), or `python3` missing/older than 3.11 | Fix the listed keys; install python >= 3.11 |

Needs host `python3 >= 3.11` (`tomllib`) for **every** `shell|console|release`. `build|stop|port|viewer|remote|rpc|test` never read the file;
`volumes` and `reset-cache` read only its `[[volume]]` table (058). A file (or a manager `files` entry) that differs from `HEAD` prints one warning and
the start proceeds. See `specs/052-target-file-start-refusal/`.

## Target image build (053)

Every `shell`, `console` and `release` start runs in an image built from the target's
`.autonomous.toml` (`[image]`: `apt`, `setup`, `[[image.manager]]`). The wrapper builds it after the
identity lookup and before the engine and volumes steps, through `scripts/target_image.py ensure`, and
exports the tag as `AUTONOMOUS_TARGET_IMAGE`; `compose.target-image.yaml` (after
`compose.published.yaml`) points `dev|console|release` at it. `build|stop|port|viewer|remote|rpc|
reset-cache|volumes|test` never build one.

- **Tag.** `autonomous-target-<segment>:<16 hex>`: a hash of the generator version (now 2; a new version
  rebuilds every target once), the base image ID,
  the normalized `[image]` table and the bytes of each manager `files` entry. Comments, whitespace and
  key order do not change it; a version in a manager file, a base rebuild or a command reorder does.
- **Layers** (base `FROM` = `autonomous-dev:local`, `autonomous-release:local` or the published
  reference): prepare, `apt`, then per manager `ENV` (its `env`, then its `path`), install, `COPY` of
  its `files` to `/opt/autonomous/target`, run (so a manager's `env` and `path` apply to its own
  `install` and `run`, and to everything after); then `setup`, the closing `AUTONOMOUS_TARGET_PATH` /
  `CLAUDE_CLI_PATH` env, a `chmod -R a+rX /opt/autonomous`, a permission check as UID 65534 over each
  manager `path` entry, and an agent CLI check. Declared commands run as root with `HOME=/opt/autonomous/home`.
- **Isolation.** No `--secret`, `--ssh`, `--build-arg`, mount or host network; the build context holds
  the `Dockerfile`, a step table and the declared manager files only, and is removed on every exit.
  Manager `files` are build inputs copied verbatim, never interpreted by the orchestrator.
- **Output.** `autonomous: image … reused`, or `building (changed: <categories>)` / `(first image of this
  segment)` with one `autonomous: step` line per step and `built`. Raw output goes to
  `~/.autonomous/target-images/<segment>/build.log` (replaced per build).
- **Failure.** Exit **84**: the failing step, the last 40 log lines, the log path, then
  `nothing was started; fix .autonomous.toml and retry`. No container, network, volume or store record
  is created and no image is removed.
- **Concurrency.** A per-segment `flock` (`build.lock`) serializes builds; the second start waits, reuses,
  and the console/release live check (75) runs again after the build.
- **Cleanup.** After a successful build, the segment's other target images that no container uses are
  removed (never `-f`; a failure only warns). `stop --purge` removes every target image of the segment
  and prints `<ref> removed`; plain `stop` removes none.
- **Session `PATH`.** The manager `path` entries (and declared-volume `path`) are prefixed to the `PATH`
  of every session's launch env (`SessionPath`), not to the orchestrator VM's. The entrypoint step
  `target_path_strip` (first step; smoke hook `target-path`) removes `AUTONOMOUS_TARGET_PATH` entries
  from `PATH` so helpers and `mise exec` run on the base toolchain.

**Dev-shape risks (not engineered around).** The dev image sets `MISE_DATA_DIR=/opt/mise`, a reserved
variable, so a target `mise` manager installs into the orchestrator's own data directory as root and
its install command may overwrite `/usr/local/bin/mise`. Manager `env` (`MISE_*`) set in the image also
reaches the orchestrator's `mise exec` in that shape. The release shape, the supported operating
shape, has neither. `mise` trust of a target's `mise.toml` is the target's job (its own `run` or
`setup`); the orchestrator names no manager. Smoke: `scripts/container-smoke.sh target-image`. See
`specs/053-target-image-build/`.

## Declared environment in the console (054)

The wrapper asks `target_image.py ensure` for `--declared-out <state-root>/target-images/<segment>/declared.json`
(JSON v1: `tag`, `apt`, `managers[].name|files|path|env`, `setup_count`; never `install`, `run` or
`setup` text; mode 0600) and exports its content as `AUTONOMOUS_DECLARED_ENV` for `shell|console|release`
starts only. `compose.target-image.yaml` passes it by name. `config/runtime.exs` captures it into
`:declared_environment` and deletes it from the OS env, so no session inherits it. The Configuration page
"declared environment" group (`Autonomous.DeclaredEnvironment`, `Web.DeclaredEnvironmentView`) is a read-only
snapshot taken at mount; a start without the wrapper, or malformed or unknown-version data, renders
`unavailable` with a reason. Editing `.autonomous.toml` changes nothing until the next start. Smoke: `scripts/container-smoke.sh target-image`. See
`specs/054-declared-environment-in-console/`.

## Run defaults in the target file (059)

`[run]` in `.autonomous.toml` declares per-target run defaults: `plan_stack`, `models.<phase>`,
`analyze.*`, `clarify.*`, `limits.*`, `bugfix.*` (070) (grammar: `specs/059-run-defaults-in-target-file/contracts/target-file-run.md`).
`target_file.py check` validates it with the rest of the file (exit 2, one block, 052 closing line);
`target_file.py run-defaults --repo <target>` prints one-line sorted JSON v1 (nothing for no/empty `[run]`).
For `shell|console|release` the wrapper exports it as `AUTONOMOUS_RUN_DEFAULTS` (`compose.target-image.yaml`
passes it by name; no `[run]` ⇒ argv byte-identical to 058). `config/runtime.exs` captures it into
`:run_defaults_raw` and deletes it from the OS env; `RunDefaults.boot!/0` re-validates and writes app env
before any child starts (invalid ⇒ `RunDefaults.InvalidError`). `[run]` never enters the image plan hash: a
`[run]`-only edit reuses the image. Edits apply after a restart. Precedence: run option > recorded
checkpoint > file > built-in default. `AUTONOMOUS_PLAN_STACK` is retired. Store schema v11 records
per-setting sources. Smoke: `scripts/container-smoke.sh run-defaults`. See `specs/059-run-defaults-in-target-file/`.

## Harness routing (066)

`[run.harness]` in `.autonomous.toml` routes each phase and non-phase session to a harness
(`specs/066-harness-routing-per-phase/contracts/target-file-run-harness.md`). It travels with the rest of `[run]`
(`AUTONOMOUS_RUN_DEFAULTS`; `run-defaults --repo` adds `"harness"` only when the table is present) and adds no
Compose overlay, mount or variable; it never enters the image plan hash. The catalog (`priv/harnesses/*.json`)
loads at boot into `:persistent_term`; `HarnessReadiness` refuses a routed harness whose CLI or credentials are
missing in the container before any run starts. `init --harness/--model` map to `AUTONOMOUS_INIT_HARNESS` /
`AUTONOMOUS_INIT_MODEL` in the `init-session` container (omitted when unset); exit 93 = harness not ready. Store
schema v12. Smoke: `scripts/container-smoke.sh harness-routing`. See `docs/runbook.md`.

## Capabilities in the target image (055)

`.autonomous.toml` `[image.capabilities]` switches on four opt-in capabilities, built into the target
image instead of the base. **Retired (feature 064):** `build --web|--desktop|--android|--docker` and
`--apt` are refused (exit 2); this file is the only way to declare a capability:

```toml
[image.capabilities]
web = { playwright = "1.49.1" }   # exact MAJOR.MINOR.PATCH; false or absent = off
desktop = true                     # virtual display + noVNC viewer stack
android = true                     # SDK + emulator image layers, /dev/kvm passthrough
docker = true                      # docker client + compose/buildx; starts the engine sidecar
```

- **Schema.** `web` is `false` or a table with an exact `playwright` version (no range, tag or
  prerelease); the others are booleans; any other key is a violation. `target_file.py check
  --print-capabilities` prints `web=<v|0> desktop=<0|1> android=<0|1> docker=<0|1>` for the wrapper.
  A manager `env` entry naming a variable a capability in use sets is refused
  (`<VAR> is set by image.capabilities.<name>`), and so is a declared volume `env` entry (`volumes.py plan`).
- **Layers.** Each capability is a recipe script in `scripts/capabilities/` (registry:
  `scripts/capabilities.py`, order `web, desktop, android, docker`), emitted after the prepare step and
  before `packages:`; it runs as root, exec form, with `HOME=/opt/autonomous/home`. Step lines read
  `capability: web (playwright 1.49.1)`, `capability: desktop`, … . The recipes in `scripts/capabilities/`
  are the only place a capability pin (docker, compose, buildx, Android tools) lives; the Playwright
  version comes from the file. The `Dockerfile` keeps one `ARG DOCKER_VERSION`, for the `engine` stage's
  base tag only, guarded equal to `docker.sh` (`capability_recipes_test`, feature 064).
- **Tag.** Only recipes in use enter the hash (name, parameters, digest of script + image variables), so a
  file with no table, or all-`false`, keeps the 053 tag, and editing a recipe not in use changes nothing.
  The fifth label `dev.autonomous.target.capabilities` feeds the start line: `building (changed: capabilities)`
  (category order `base, capabilities, packages, manager files, setup`; an older image without the label
  compares as none).
- **Start step 5a (`capabilities_apply`).** `--viewer` needs `desktop = true` (exit 2, nothing created);
  `docker = true` starts one engine sidecar (Compose >= 2.24.4, else 3), building
  `autonomous-engine:local` through `target_image.py engine` when it is missing (84 on failure, not
  with `--published`, which pulls it); `android = true` adds `/dev/kvm` (unusable
  KVM warns and continues; allowed with `--published`). No capability: the start argv is the
  054 one.
- **Failure.** A failed recipe exits 84 naming the capability step; nothing starts and no image is removed.
- **Configuration.** The declared-environment JSON v1 gains `capabilities` (`web` string or `null`, three
  booleans; never recipe text or pins); the page lists the ones on (with the Playwright version) or
  `no capabilities declared`; pre-055 data renders as none.

Smoke: `scripts/container-smoke.sh capabilities` (scenarios a–j; real engine and network). See
`specs/055-capabilities-in-target-image/`.

## Private registries (060)

`[[registry]]` in `.autonomous.toml` plus host variables `AUTONOMOUS_REGISTRY_TOKEN_<NAME>` (see
`docs/runbook.md`). Start order: step 5 (`target_file.py registries`, exit 85, last call of the step) and
step 8a `registries_apply` (names-only Compose overlay `<state>/registries/<segment>/applied.compose.json`
for `dev|console|release`, never `engine`; one summary line with names). Step 8 passes one
`--secret id=<name>,env=<VAR>` per registry; each manager/setup `RUN` mounts them and exports the tokens for
that step only, then `target_image.py` scans the saved layers and exits 84 on a hit. These are *package*
registry tokens, unrelated to the 049 image-registry login (`docker login ghcr.io`), which the wrapper still
never reads. Smoke: `scripts/container-smoke.sh registries`.

## CI fixture target image (056)

The `images` job builds a target image from the committed fixture `test/fixtures/ci_target/`
(`.autonomous.toml` + `bin/fixture-tool`) on top of `autonomous-release:ci`, so a base-image or recipe
change that breaks the capabilities build fails CI before a release. The fixture turns on `web`
(Playwright pinned in the fixture file, an exact `X.Y.Z`), `desktop` and `docker`; `android` stays
off (local smoke only). Steps: validate the file (`target_file.py check`), `build fixture`
(`target_image.py ensure`, default buildx builder, no cache), then `entrypoint|browsers|display|viewer`
plus `manager`, `package` and `docker` checks under `1003:1004`, then `stop fixture` (`if: always()`).
Nothing is pushed or published; `publish` is untouched. Local repro: `scripts/ci/image-runtime-check.sh
build fixture test/fixtures/ci_target autonomous-release:ci`, then the checks in `quickstart.md`. See
`specs/056-fixture-target-image-in-ci/`.

## System packages (037)

A target whose build or tests need operating-system packages (headers,
`pkg-config`, native libraries — the mod-player incident was `libasound2-dev`) gets
them in one of two ways.

**Default packages (`scripts/apt/base-packages`).** A committed list, one Debian package
name per line (`#` comments allowed), installed in the `base` stage of every image —
local dev and release builds **and** the CI-built images published to GHCR, which cannot
take extra packages. It ships `build-essential` and `make` (cgo, `go test -race`, native
extensions). The list is copied into the image at `/etc/autonomous/base-apt-packages`;
the CI runtime check and `scripts/container-smoke.sh sysdeps` verify every entry is
installed, and `base_apt_packages_guard_test` checks the names in the default suite.
Every entry grows every image: add only what most targets need, and use `image.apt` for the
rest.

**Declare the rest per target (`image.apt`).** List the packages under `image.apt` in the target's
`.autonomous.toml`; they are installed into that target's image (feature 053), never into the shared
base. Names must look like a Debian package (`name`, optional `:arch`, optional `=version`) or
`target_file.py check` refuses the file (exit 2). An unknown package fails the target image build
(exit 84) and apt names it (`E: Unable to locate package …`).

**Retired (feature 064): `build --apt`.** The flag is refused with exit 2
(`retired option(s) --apt: declare image.apt in .autonomous.toml instead`) on `build`, `shell`,
`console` and `release`; the base image has no extra-package block and no
`/etc/autonomous/apt-packages` record.

**Agent root is retired (feature 063).** Sessions cannot install packages: the image has no `sudo`,
and a session's environment is exactly what `.autonomous.toml` declares (`image.apt`, `image.setup`,
`image.manager`). `--agent-root` is refused on every command with exit 2, before any docker call; declare
the packages in `image.apt` or an install step in `image.setup` instead.

When a session cannot proceed for a missing dependency it stops and appends `## NEEDS HUMAN` (one bullet
per dependency, name in backticks) to its feature's `spec.md`; the feature is escalated with
`needs human — missing dependencies: <names>`. Declare the dependency in `.autonomous.toml`, merge that
change, restart the container (`scripts/autonomous stop`, then start), and continue the run: the resumed
session checks each name and deletes the section when all are present. A pull request that changes
`.autonomous.toml` or a declared manager file says in its body that the change takes effect after merge
and restart. See `docs/runbook.md`.

Check an image with `scripts/container-smoke.sh sysdeps` (`SMOKE_IMAGE=autonomous-release:local`
for the release image; `SMOKE_SYSDEPS_PROBE` overrides the probe package, default `pkg-config`).

## User-defined volumes (041)

A target can keep toolchains, package caches and build output across stop/start and image
rebuilds in operator-declared **Docker named volumes**. Nothing is declared by default; with
no declaration the start path is byte-identical to before (no docker call, no output, no
overlay).

- **Where (058).** `[[volume]]` entries in the target's tracked `.autonomous.toml`, validated by
  `target_file.py` with the rest of the file (one block of violations, exit 2, nothing started).
  Sessions never see the file. `scripts/autonomous volumes --target <repo>` prints the file path,
  entries, present/absent per volume, `kept, not declared` leftovers and the validation result.
  `volumes --init` is retired (exit 2).
- **Migration from the host file.** A host `${XDG_CONFIG_HOME:-$HOME/.config}/autonomous/targets/<segment>/volumes.toml`
  now refuses `shell|console|release` (exit 2, nothing created). Move its `[[volume]]` entries into
  `.autonomous.toml` unchanged, delete the host file, commit, start. Names, labels and mounts are
  identical, so existing volumes and their data are reused. A `[[volume]]`-only edit does not
  rebuild the image.
- **Format.** Any number of `[[volume]]` entries (order matters): `name` (lowercase slug,
  unique), `path` (absolute container path; recommended parent
  `/var/lib/autonomous/volumes/<name>`), optional `env` (literal strings, no `$VAR`
  expansion) and `path_dirs` (directories inside the entry's own `path`).
- **Validation.** Every violation is reported (entry + reason) before any container, volume or
  overlay exists; exit 2. Refused: duplicate or non-slug names; relative, non-normalized or
  `:`/`,`/control-character paths; a path equal to, inside or enclosing the target repo, the
  worktree root, the state root, `/workspace` (incl. `_build`, `deps`), `/app`, the agent
  config (`/home/autonomous/.claude`, `.claude.json`) or `/`, `/home`, `/home/autonomous`;
  two entries equal or nested; a variable set by two entries, by an entry and an `image.manager`
  or capability; a path that overlaps an `image.manager` path.
- **Reserved variables.** `AUTONOMOUS_*`, `RELEASE_*`, `PATH`, `HOME`, `SHELL`, `USER`,
  `MIX_ENV`, `PHX_SERVER`, `COMPOSE_PROJECT_NAME`, `DISPLAY`, `GH_TOKEN`, `GITHUB_TOKEN`, `GH_CONFIG_DIR`, `SSH_AUTH_SOCK`, `ANTHROPIC_API_KEY`,
  `CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_DEFAULT_OPUS_MODEL`, `ANTHROPIC_DEFAULT_SONNET_MODEL`,
  `CLAUDE_CONFIG_DIR`, `MISE_TRUSTED_CONFIG_PATHS`, `MISE_YES`. A suite test fails when the
  entrypoint or `compose.yaml` starts setting a variable that is in neither this list nor the
  overridable set (`MISE_DATA_DIR`, `MIX_HOME`, `HEX_HOME`, `PLAYWRIGHT_BROWSERS_PATH`, …).
- **`PATH`.** `path_dirs` are prepended (entry order, then listed order) to the image `PATH`
  for the container, every session and the operator shell (the dev-shape entrypoint
  re-prepends them inside `mise exec`).
- **Overriding an image variable** (e.g. `MISE_DATA_DIR`) is allowed and prints a notice at
  start. Consequence: the volume starts empty, so the first dev-shape start reinstalls the
  orchestrator's own Erlang/Elixir into it (long, once); the release shape has no mise.
- **Mechanics.** Each start: `docker volume create` with labels `dev.autonomous.kind=user-volume`,
  `dev.autonomous.segment`, `dev.autonomous.volume`; one provisioning container
  (`--user 0:0`, non-recursive `chown` of mount roots) so the container user can write; a
  regenerated `applied.compose.json` overlay (`0600`, under `<state-root>/volumes/<segment>/`) appended with `-f`. The applied set is
  exported as `AUTONOMOUS_VOLUMES` (JSON, `version: 1`) and shown in Configuration.
- **Worktrees are unchanged** (FR-025a): they stay host directories under the state root.
  Declare volumes only for data that should live *outside* the worktree.
- **Isolation.** Volume names are `autonomous-<segment>_vol-<name>`: two targets using the same
  `name` never share data.
- **Reset.** `scripts/autonomous reset-cache --target <repo> [--volume <name>]...` (all when no
  `--volume`) removes declared volumes of a **stopped** instance (exit 75 while any container of
  the project exists); idempotent (`not present`); a volume lacking our labels is never
  removed (exit 1). `stop --purge` additionally removes every `user-volume` of the segment.
- **No longer declared.** Removing an entry does not delete its volume: `volumes` lists it as
  `kept, not declared — remove with: docker volume rm <name>`.
- **Security.** Volumes are container-engine storage with no host path; the declaration's
  contents never reach a container or log beyond the applied set.

Worked examples (more in `specs/041-user-defined-volumes/quickstart.md`):

```toml
# Rust — toolchains + build output
[[volume]]
name = "rust-toolchains"
path = "/var/lib/autonomous/volumes/rust-toolchains"
path_dirs = ["/var/lib/autonomous/volumes/rust-toolchains/cargo/bin"]
[volume.env]
RUSTUP_HOME = "/var/lib/autonomous/volumes/rust-toolchains/rustup"
CARGO_HOME  = "/var/lib/autonomous/volumes/rust-toolchains/cargo"

[[volume]]
name = "cargo-target"
path = "/var/lib/autonomous/volumes/cargo-target"
env = { CARGO_TARGET_DIR = "/var/lib/autonomous/volumes/cargo-target" }
```

```toml
# Node + pnpm — package store (adding MISE_DATA_DIR keeps mise-managed node; see override note)
[[volume]]
name = "pnpm-store"
path = "/var/lib/autonomous/volumes/pnpm-store"
env = { npm_config_store_dir = "/var/lib/autonomous/volumes/pnpm-store" }
```

```toml
# Elixir — Mix/Hex caches, deps and build output
[[volume]]
name = "mix-hex"
path = "/var/lib/autonomous/volumes/mix-hex"
[volume.env]
MIX_HOME = "/var/lib/autonomous/volumes/mix-hex/mix"
HEX_HOME = "/var/lib/autonomous/volumes/mix-hex/hex"

[[volume]]
name = "mix-build"
path = "/var/lib/autonomous/volumes/mix-build"
[volume.env]
MIX_DEPS_PATH  = "/var/lib/autonomous/volumes/mix-build/deps"
MIX_BUILD_ROOT = "/var/lib/autonomous/volumes/mix-build/_build"
```

```toml
# Python — venv + pip cache
[[volume]]
name = "python"
path = "/var/lib/autonomous/volumes/python"
path_dirs = ["/var/lib/autonomous/volumes/python/venv/bin"]
[volume.env]
VIRTUAL_ENV = "/var/lib/autonomous/volumes/python/venv"
PIP_CACHE_DIR = "/var/lib/autonomous/volumes/python/pip-cache"
```

## Release shape

`scripts/autonomous build --release` builds `autonomous-release:local`: a `mix release` on
the base image (git, `gh`, the agent CLI) with no mise, no Erlang/Elixir install and no
sources at runtime.

```bash
scripts/autonomous release --target ../ledgerlite    # detached
scripts/autonomous remote  --target ../ledgerlite    # remote console (iex) into it; needs a terminal
scripts/autonomous rpc     --target ../ledgerlite 'Autonomous.print_status()'   # one expression, scriptable
scripts/autonomous port    --target ../ledgerlite    # console address
```

- **`remote` needs a terminal; script with `rpc`.** When the remote shell's input ends
  (a pipe, a heredoc, `ssh` without `-t`), IEx calls `System.halt/1`, and under
  `--remsh` that runs on the release node: the release exits 0 and any run in flight
  stops with it. `remote` therefore refuses with exit 2 when stdin is not a terminal.
  `rpc` runs `bin/autonomous rpc` instead: it evaluates one expression on the node
  with no shell attached and prints what the expression writes (wrap a value in
  `IO.inspect/2` to see it).

- **Secret.** The release refuses to start without `AUTONOMOUS_SECRET_KEY_BASE` (≥ 64
  bytes), naming the variable. Generate one and put it in `.env` (git-ignored):
  `openssl rand -base64 48` yields 64 characters.
- **Cookie.** Generated once per instance by the entrypoint (`0600`, under the instance
  directory); never baked into an image.
- **Persistence.** The store is under the state root, so `docker compose restart release`
  keeps history with no node mismatch.

## Published images (049)

CI publishes two images to GitHub Container Registry on every merge to `main` and every
`vX.Y.Z` tag: `ghcr.io/rzcastilho/autonomous-release` and
`ghcr.io/rzcastilho/autonomous-engine` (private packages). References: `X.Y.Z`, `edge`
(latest `main`), `latest` (latest version), `sha-<12 hex>` (a commit; kept 30 days only
when no version points at it).

- **Minimal base (057).** The release image carries only the orchestrator runtime: Erlang/Elixir
  release, `git`, `ssh`, `python3`, Node, `gh` and the Claude Code CLI. No browser, virtual
  display or viewer, Android SDK, container client, `sudo` or `mise`. Since feature 050 the
  images run under **any non-root host UID/GID** (they are built for 1000:1000 and say so in
  their `dev.autonomous.uid|gid` labels, plus `dev.autonomous.identity=any`). `shell` and
  `console` stay local (they compile your checkout).
- **Migration.** Declare what the target needs under `[image.capabilities]` in
  `.autonomous.toml` (`web`, `desktop`, `docker`; see feature 055). Every capability, system
  package and toolchain is available on a published base through that file. `--viewer` needs
  `desktop = true` (exit 2 otherwise); `docker = true` starts the engine sidecar (the published engine
  image is pulled with the release image).

**Any host identity (050).** The container starts as `--user <uid>:<gid>` of the host
operator. When that UID has no account entry the entrypoint step `account_identity`
generates a private `passwd`/`group` under `/tmp/autonomous-nss/` and activates it with
`nss_wrapper` (`LD_PRELOAD`), so `id`, `git`, `ssh`, Node and Python resolve the user
`autonomous` with home `/home/autonomous`; setuid binaries ignore the preload. That home
is mode `1777` (and `/app/tmp` in the release image), so any UID can write it. With
`docker = true` the published engine sidecar starts as root through `scripts/engine-identity.sh`
(the sidecar is the one container that is already privileged; sessions reach it only
through the daemon), re-creates the `rootless` account with the operator's UID/GID, chowns
the storage volume root only when empty, and drops to that account: the daemon never runs
as root. The same identity is root-refused: a root host (UID or GID 0) is not supported.
Named volumes (engine storage, declared volumes) written under one identity are not reused
under another: clear them with `reset-cache` (`reset-cache --engine`) or `stop --purge`.

```bash
docker login ghcr.io                                   # your own login; the wrapper never touches it
scripts/autonomous release --target ../ledgerlite --published edge          # or 0.4.0 | latest | sha-0123456789ab
scripts/autonomous release --target ../ledgerlite --published 0.4.0 --viewer  # target must declare desktop = true (and docker = true for the sidecar) under [image.capabilities]
scripts/autonomous port|viewer|stop|remote --target ../ledgerlite           # work with no local build
```

The wrapper checks, before creating any container, network or volume: reference grammar,
host identity (not root), `docker pull`, and the image's identity label
(`dev.autonomous.identity=any`; a pre-050 reference without it runs only as 1000:1000). It then starts with `compose.published.yaml` (plus
`compose.published-engine.yaml` with `docker = true`), `--no-build --pull never`, and prints
`image    <full reference>`. The reference is recorded in `~/.autonomous/published-release`
so `stop`, `port`, `viewer`, `remote` and `rpc` find the instance when no local image exists
(order: local dev image, local release image, recorded reference). `AUTONOMOUS_REGISTRY`
overrides the registry prefix (default `ghcr.io/rzcastilho`).

| Exit | Meaning | Do |
|---|---|---|
| 79 | `--published` with `shell`/`console` | Use `release`, or build locally |
| 2 | A retired option (`--web`, `--desktop`, `--android`, `--docker`, `--apt`; feature 064), with or without `--published` | Declare the named `.autonomous.toml` key |
| 80 | Host identity cannot run this selection: root host (UID or GID 0), or a reference that predates any-identity support (no `dev.autonomous.identity` label) on a host other than 1000:1000, or labels not 1000:1000 | Start as a non-root user, pick a newer reference, or `scripts/autonomous build --release` |
| 81 | Published image not found | Check the reference; `sha-…` references expire after 30 days |
| 82 | Registry denied access | `docker login ghcr.io` with a token that has `read:packages` |
| 2 | Reference outside `X.Y.Z \| edge \| latest \| sha-<12 hex>` | Fix the reference |

Other pull failures exit 1 with the Docker message. Smoke: `scripts/container-smoke.sh us4
<ref>` runs the release check against a published reference. See `docs/runbook.md`
(*CI/CD pipeline and image releases*), `specs/049-ci-cd-pipeline/`.

## Agent adapter and native toolchain (065)

Sessions run through `jido_harness` v3 over ACP: the harness spawns `claude-agent-acp` (npm
`@agentclientprotocol/claude-agent-acp`) in front of the `claude` CLI. Every image installs it from the
`Dockerfile` (`ARG CLAUDE_AGENT_ACP_VERSION`, equal to the version the harness pins; guard
`acp_adapter_pin_test`). The entrypoint's `acp_adapter` step requires it on `PATH` with a version and dies
`claude-agent-acp is not installed in this image ... rebuild the image` otherwise, so an image built before 065
must be rebuilt. The harness compiles a native process helper at `mix compile` (C++17: `g++`, `make`,
`erl_interface` headers), so the build stage carries `build-essential`; the release needs no toolchain.
**Frame limit:** `config :jido_harness, :acp_max_frame_bytes` is 16 MiB (a 6 MB attachment is read into one
frame; `Attachments.Limits` derives from it) and the process manager's `memory_bytes` is 32 MiB, at least two
frames (a frame larger than it ends the session as `output_gap`). Retired: the Claude SDK transport, the
turn limit and inline `--settings`. See `docs/harness-contract.md`, `docs/enforcement.md`.

## Console

`scripts/autonomous console --target <repo> [--port <n>]` starts a detached
`mix phx.server` (the `console` service) and returns once the console answers; the start
lines name the loopback address. The entrypoint spells `phx.server` out as
`serve_endpoints` + `mix run --no-halt`, so an agent session's `pkill -f phx.server`
(aimed at the target's own server) cannot match the orchestrator's VM. `scripts/autonomous port --target <repo>` prints the
address of any running instance (shell, console or release).

- The image binds `0.0.0.0` *inside* the container; Compose publishes it as
  `127.0.0.1:<port>:4000`, so only the operator's machine reaches it (FR-021). From another
  machine on the LAN the connection is refused; tunnel with `ssh -L` to watch remotely.
- No `--port`: the wrapper picks a free loopback port and prints it. A busy `--port` exits
  76 naming it.
- `AUTONOMOUS_CONSOLE_HOST` (default `localhost`) feeds the endpoint URL; origin checks
  accept `//localhost` and `//127.0.0.1` on any port because the host port is chosen at
  start.

## Container engine sidecar (046)

Opt-in. For targets whose build or tests start containers (compose files,
test-containers libraries). Without `docker = true` in the target's `.autonomous.toml`
nothing here applies and every docker call the wrapper makes is unchanged. **Retired (feature
064):** `--docker` on `build`, `shell`, `console` and `release` is refused with exit 2 naming
`image.capabilities.docker`; `build` builds only `dev` (and `release`), never the engine.

```toml
[image.capabilities]
docker = true    # client in the target image; the start builds autonomous-engine:local when missing
```

```bash
scripts/autonomous console --target <repo>               # also: shell, release
scripts/autonomous stop --target <repo> [--purge]
scripts/autonomous reset-cache --target <repo> --engine  # removes only the engine storage volume
```

**Architecture.** A `privileged` sidecar (`engine` service, `compose.engine.yaml`) runs a
**rootless** engine as the operator's uid on `tcp://127.0.0.1:2375`. The agent container
joins the sidecar's network namespace (`network_mode: service:engine`), so `DOCKER_HOST`
and published ports are plain loopback. The agent container gains no privilege,
capability, device or socket mount; the host's `docker.sock` is never mounted (a guard
test fails if it appears). A privileged container started by a session is privileged only
inside the rootless engine, so it cannot reach the host. Port `2375` is not published;
only the console port is.

**Same-path mount.** The sidecar mounts the repo and the state root at the same paths as
the agent, so `-v <worktree>:<worktree>` from a session resolves. Bind mounts outside
those trees are not visible to the engine: stage files under the worktree.

**Rootless limits.** Files written by containers as non-root users appear owned by
subordinate ids, not the operator's. overlay2 needs a kernel ≥ 5.11; cgroup resource
limits may be unavailable. Compose ≥ 2.24.4 is required on the host.

**Reserved.** The sidecar owns the hostname, the console port and the extra host; the
agent services have those keys reset.

**Storage and cleanup.** Pulled images persist in a labelled volume
(`dev.autonomous.kind=engine-storage`) across `stop`; `stop --purge` also removes it and
`reset-cache --engine` clears it alone (exit 75 while any project container exists).
The orchestrator removes all containers, networks and volumes (never images or build
cache) at every phase boundary; a failure logs loudly and never changes an outcome.

**Exit codes.** `77` — the sidecar could not start (host refused a privileged container;
use Docker Engine on Linux or Docker Desktop with privileged containers allowed). `78` —
the engine was not ready within `AUTONOMOUS_ENGINE_TIMEOUT` (seconds, default 60), at the
wrapper or at the entrypoint probe. Both remove what the wrapper created. `5` — the agent
image has no docker client, or the published engine image is missing (the message names
`image.capabilities.docker`). `3` — Compose too old.

**Smoke.** `scripts/container-smoke.sh engine` (dev image) and
`SMOKE_IMAGE=autonomous-release:local scripts/container-smoke.sh engine` (release).
See `specs/046-docker-sidecar/quickstart.md`.

## `init`: an agent writes the first target file (061)

`scripts/autonomous init --target <repo> [--with-login] [--no-ssh-agent]` is the only command that writes
`.autonomous.toml`, and only as a commit on branch `autonomous-init` of a worktree. It reuses the
`dev`/`release`/recorded-published base image selection of `shell` (no target image exists yet, so the agent
runs in the base image) and refuses every other option (`unknown option`, 2).

- **Order.** options, Compose, target, `.autonomous.toml` present ⇒ 86 (no docker call), `python3`/`flock`,
  identity, `flock -n` on `<state_root>/init/<segment>/init.lock` ⇒ 87, state dir `<stamp>/` (0700),
  git-dir snapshot, attempt 1, checks 1-3, optional retry, commit, report.
- **`init-session` entrypoint.** A one-off `compose run --rm --no-deps -T` container (SSH agent and `gh`
  overlays as for `shell`, never the engine) whose entrypoint runs `Autonomous.Init.Cli`: preparation
  (refusals 86/87/88, fetch, worktree) on attempt 1, then the recorded session. It starts only the session
  stack (`Init.Runtime`), never the application, store or endpoint. The agent gets no publishing
  credential. Exit 0 session ok, 86/87/88 passed through, anything else ⇒ 89.
- **Host side.** `scripts/target_init.py` (stdlib: `snapshot|scope|feedback|commit|report|field|header|session`)
  runs the checks, the commit and the report with `GIT_CONFIG_*` forcing `core.fsmonitor=false` and
  `core.hooksPath=/dev/null`. `flock` (util-linux) is a host requirement.
- **State dir** `<state_root>/init/<segment>/<stamp>/`: `prepare.json`, `attempt-<n>.gitdir.json`,
  `attempt-<n>.session.json`, `attempt-<n>.check<k>.txt`, `attempt-1.feedback.txt`, `result.json`.
  Conversations live under `<state_root>/transcripts/<segment>/init/`.
- **Check 3** builds the image of the committed bytes; a later `console` start on the same base reuses it
  (no `building` line). Declared `[[registry]]` tokens are named in a note before the build.
- **Publishing (feature 062).** After the commit: step 15a `target_init.py body` writes `pr-body.md`; 16 a
  third `init-session` run (`AUTONOMOUS_INIT_ATTEMPT=publish`, no session, no model cost, SSH agent and `gh`
  overlays) runs `Init.Publish` (push without force, `gh pr create`); 17 removes the worktree (a failure is
  reported, never fatal; the branch stays as the PR head); 18 reports the URL. Exits: 90 missing credential,
  91 publish failure, 92 open PR found, 93 harness not ready (feature 066); 86/87/88/90/92/93 remove this run's state dir.
- Smoke: `scripts/container-smoke.sh init` and `init-pr`. See `docs/runbook.md`.

## Stopping cleanly

Leave `iex` with `System.stop()` (or `:init.stop()`). A hard halt (`System.halt/1`,
Ctrl+C twice) right after a write can lose the tail of the Mnesia log: in the smoke check a
run was written and the VM halted immediately, and the recreated container listed no runs;
the same write followed by `:init.stop()` survived. A container restart (`docker compose restart release`, SIGTERM) kept history in
the release smoke check.

## Testing capabilities (opt-in)

Orchestrated sessions can test web, desktop and Android applications **inside the
container**. Each capability is declared in the target's `.autonomous.toml`
(`[image.capabilities]`, feature 055) and built into that target's image; the base images carry
none of them. **Retired (feature 064):** the `--web`, `--desktop`, `--android` build options and
the `--android` start option are refused with exit 2 naming the key below.

| Capability | `[image.capabilities]` key | Adds | Start option |
|---|---|---|---|
| Web | `web = { playwright = "X.Y.Z" }` | Playwright with Chromium, Firefox and WebKit in `/opt/ms-playwright` | — |
| Desktop | `desktop = true` | Xvfb, `xdotool`, ImageMagick (`import`), `x11vnc` + noVNC, fonts, Electron libraries | `--viewer` |
| Android | `android = true` | JDK 17, Android cmdline-tools, `platform-tools`, `emulator`, one pinned system image and an AVD; `/dev/kvm` passthrough at start | — |
| Docker | `docker = true` | Docker client in the target image; the start adds the engine sidecar (see *Container engine sidecar*) | — |

```bash
scripts/autonomous console --target <repo> --viewer            # desktop viewer on loopback
scripts/autonomous viewer  --target <repo>                     # prints http://127.0.0.1:<port>/vnc.html
```

Set `AUTONOMOUS_DISPLAY=1` in `.env` to have the entrypoint start Xvfb on `:99` (and export
`DISPLAY=:99`) without the viewer. `--viewer` implies it and publishes noVNC on
`127.0.0.1` only (`AUTONOMOUS_VIEWER_PORT` picks the port; empty = Docker picks one).

All three run from an ordinary orchestrated session; nothing extra is needed.

### Web

- **Match the Playwright version.** The target's `@playwright/test` (or `playwright`) must be
  the version the image carries, or it looks for a browser build that is not there. Declare the same
  version in `web = { playwright = "<x.y.z>" }` (the file is the only place a Playwright version is
  set; `PLAYWRIGHT_VERSION` is refused by `build` with exit 2). `PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1` is set,
  so a mismatch fails fast instead of downloading.
- **Chromium sandbox.** The container has no extra privileges, so Chromium cannot create its
  own sandbox. Launch with `chromiumSandbox: false` (Playwright option) rather than adding
  `--privileged` or `SYS_ADMIN`. Firefox and WebKit need nothing.
- `shm_size: 1gb` is already set in `compose.yaml`; browsers crash with the 64 MB default.

### Desktop

Run a program under the display, click and capture: `xdotool mousemove 10 10 click 1`,
`import -window root shot.png`. The screen size is `AUTONOMOUS_DISPLAY_SIZE`
(default `1280x800x24`). The viewer is for a human watching; it needs no password because it
is reachable only from the operator's machine.

### Pre-fetching dependencies (FR-027a)

An orchestrated session may run package-manager downloads (`npm install`, `pip install`,
`mix deps.get`, Gradle), but the build should not depend on them mid-run. Fetch before the
run, outside the orchestrated session: run `npm ci`, `mix deps.get` or
`./gradlew --refresh-dependencies` in the target (or in `scripts/autonomous shell`) so the
tests then work from the local cache.

### Not supported

iOS, macOS and Windows applications cannot run in a Linux container. Use an external runner
(a macOS/Windows CI machine or device farm) and have the session call it; this feature does
not provide one (FR-028).

## Android

Two ways to get a device, chosen at runtime by `android-emulator` (on `PATH` of every image; the SDK
comes from `android = true`):

1. **In-container emulator.** Needs `/dev/kvm` on the host. `android = true` adds
   `compose.android.yaml` at start, passing `/dev/kvm` through with the device's group id
   (`AUTONOMOUS_KVM_GID`, read from the host by the wrapper — on most distros the `kvm` group).
   `android-emulator` then starts `emulator -avd autonomous -no-window -no-audio -accel on`
   and waits for `sys.boot_completed`. No privileged mode, no added capabilities.
2. **Host adb fallback.** Without `/dev/kvm`, point at an adb server on the host: run
   `adb -a -P 5037 nodaemon server` there (device or emulator attached), and the container
   reaches it at `host.docker.internal:5037` (mapped to the host gateway in `compose.yaml`).
   Set `ADB_SERVER_SOCKET=tcp:host.docker.internal:5037` or let `android-emulator` detect it.

With neither, `android-emulator` exits non-zero and prints both options. Without `/dev/kvm`
the wrapper warns and does not add the override, so the fallback still starts.

The target image grows by several GB with `android = true` (JDK, SDK, emulator, one system image).
The system image and platform are pinned in `scripts/capabilities/android.sh` (the recipe; its bytes
feed the image hash, so editing it re-tags every target image that uses it); the AVD is created at
build time under `/opt/android` and is writable by any uid.

## Attachments (047)

Attachments need no image, mount or environment change: they are files committed into the worktree
and read with `Read`.

## Session environment isolation (068)

Sessions inherit the container environment except the orchestrator's own runtime variables:
`MIX_ENV`, `MIX_ARCHIVES`, `PHX_SERVER`, `ROOTDIR`, `BINDIR`, `EMU`, `PROGNAME` and every `RELEASE_*` variable. They configure the orchestrator VM (release scripts, Erlang start, Phoenix) and corrupted a
target's own build when inherited (a `MIX_ENV=prod` agent resolved the wrong config). `SessionEnv`
unsets them through the request `env` overlay (`false` value); the orchestrator VM is untouched, and
`MIX_HOME`, `HEX_HOME`, `MISE_*`, `AUTONOMOUS_*`, toolchain defaults and `PATH` handling are unchanged.
A target that needs one of them declares it in `.autonomous.toml` (manager `env` or `[[volume]]` `env`);
the declared value then reaches every session. `MIX_ENV` is declarable since 068; `RELEASE_*` and
`PHX_SERVER` stay reserved. Guard: `session_env_isolation_test`. See `specs/068-session-env-isolation/`.
