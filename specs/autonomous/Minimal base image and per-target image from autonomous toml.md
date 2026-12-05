# Minimal base image and per-target image from `.autonomous.toml`

**Status**: Draft macro specification · **Date**: 2026-11-20 · **Baseline**: `main@03f4f7d` (constitution 8.0.0, store schema v10)

This document is the input for a wave breakdown and for `/speckit.specify`. It fixes the decisions
already taken, states the requirements, and lists the decisions still open. It contains no plan,
no tasks and no code.

Pinned technology (hard constraints, not choices of this document): the container runtime and
image build already used by `scripts/autonomous`, the GitHub Actions + GHCR pipeline of feature 049,
TOML as the file format, and the host-side stdlib Python parsing introduced by feature 041.

---

## 1. Problem and goals

### 1.1 What hurts today

1. **One image serves every target.** `compose.yaml:49` says it directly: `image: autonomous-dev:local
   # explicit: one build serves every per-target project`. The image build receives nothing from the
   target (`scripts/autonomous:696` passes the orchestrator checkout as `AUTONOMOUS_REPO`).
2. **The published image is a fixed, heavy flavor.** `docker-bake.hcl:27-47` pins
   `WITH_WEB=1`, `WITH_DESKTOP=1`, `WITH_DOCKER=1`: Playwright with three browsers, a desktop stack
   (Xvfb, VNC, GTK libraries) and a container client, for every target, whether it needs them or not.
3. **It still misses what targets need.** No language toolchain is in the image beyond
   `build-essential` and `make` (`scripts/apt/base-packages:14-15`). Nothing reads the target's
   `mise.toml` or `.tool-versions`; `MISE_TRUSTED_CONFIG_PATHS` trusts only the orchestrator's own
   paths (`Dockerfile:212`). Sessions install toolchains at run time, by hand, on every new repo.
4. **Target needs are spread over five places**, none of them tracked with the target:
   build flags (`--web --desktop --android --apt --agent-root --docker`), a host-only
   `volumes.toml` (feature 041), variables in the orchestrator's `.env` (`AUTONOMOUS_PLAN_STACK`,
   `PLAYWRIGHT_VERSION`), orchestrator app-env defaults sized from particular targets
   (`config/config.exs:158-161`), and the operator's memory.
5. **Three of those needs cannot be met with a published image at all.** Android, `--apt` and
   `--agent-root` are local-only (`docs/container.md:312-318`), so an operator on a published image
   has no supported way to add one system package.

### 1.2 Goals

- G1. CI publishes one **minimal base image**: the orchestrator and what every session needs, nothing
  a single target needs.
- G2. Each target repository tracks **one file**, `.autonomous.toml`, that declares everything needed
  to run that repository autonomously.
- G3. The image that runs a target is **built from that file**, locally, as a thin layer on the base.
- G4. An **agent** generates the first file: `init` runs an agent session that scans the repository
  and proposes the file as a pull request.
- G5. Net **removal** of mechanisms: build flags, the fixed flavor, agent root, the host-only volume
  declaration.

### 1.3 Non-goals

- Removing the container. The container stays the boundary (constitution Principle III).
- Building target images in the target's CI, or publishing them to a registry.
- Declaring build, test or lint commands in the file.
- Storing secrets, tokens or host variable names in the file.
- Per-target session permissions or sandbox rules.
- Inferring a target's needs with orchestrator code (see FR-5.1).

### 1.4 Decisions taken

| # | Topic | Decision |
|---|---|---|
| D1 | Where the target image is built | Locally, by `scripts/autonomous`, as a layer FROM the base |
| D2 | Expressiveness | Typed keys (managers, system packages, capabilities) plus ordered shell `setup` steps |
| D3 | Toolchain managers | None is built into the base or known to the orchestrator. The file declares each manager free-form: how to install it, how it installs the tools, what it exports |
| D4 | Tool versions | Stay in the target's own manager files (`mise.toml`, `.tool-versions`, `rust-toolchain.toml`, …). The file names them; the build copies and hashes them. Versions are never restated in `.autonomous.toml` |
| D5 | Configuration that moves into the file | Volumes (feature 041), run-setting defaults, private registry declarations |
| D6 | Configuration that stays out | Build/test commands, `pr_base`/`pr_remote`, host and instance settings, secrets |
| D7 | Who generates the file | An agent, always. The orchestrator ships no scanner or heuristic for target needs |
| D8 | `init` output | A pull request against the target |
| D9 | Target without the file | Start refused; the message names `init` |
| D10 | Which copy is read | The operator checkout's working tree; never a feature worktree |
| D11 | Agent root (`--agent-root`) | Removed entirely |

### 1.5 What exists, what replaces it, what is deleted

| Today | Replaced by | Deleted |
|---|---|---|
| Published flavor `web,desktop,docker` baked into the `base` stage (`Dockerfile:90-112`, `:184-204`) | Minimal base (section 3) | `WITH_WEB`, `WITH_DESKTOP`, `WITH_DOCKER` in `docker-bake.hcl`; `browsers`, `display`, `viewer` steps of the CI check on the published image |
| Build flags `--web --desktop --android --apt --docker` (`scripts/autonomous:700-716`) | `[image]` keys; capability recipes owned by the orchestrator, applied in the target layer | The flags, `EXTRA_APT_PACKAGES`, `/etc/autonomous/apt-packages`, the exit-79 refusals for build-only flags with `--published` |
| `--agent-root`: sudo in the image, entrypoint `agent_root` step, `AgentRoot`, prompt note, console row (feature 037) | A missing dependency fails the feature and names it; the operator edits the file; the next start or continue rebuilds | `WITH_AGENT_ROOT`, the entrypoint step, `AgentRoot`, `AgentRootView`, `AUTONOMOUS_AGENT_ROOT` |
| Host-only `${XDG_CONFIG_HOME}/autonomous/targets/<segment>/volumes.toml` and `volumes --init` (feature 041) | `[[volume]]` entries in the tracked file, same schema and rules | The host declaration file, its location guard (`scripts/autonomous:470-483`), `volumes --init` and its starter text |
| Sessions installing toolchains at run time | `[[image.manager]]` entries, installed at image build | No code; the practice ends |
| Run-setting defaults in orchestrator app env and `AUTONOMOUS_PLAN_STACK` | `[run]` tables as per-target defaults | `AUTONOMOUS_PLAN_STACK` |
| `PLAYWRIGHT_VERSION` from the operator's shell (`compose.yaml:63`) | `capabilities.web.playwright` in the file | The shell variable |
| One image tag for all targets | `autonomous-target-<segment>:<hash>` | The `--docker` start flag (the engine sidecar follows the `docker` capability) |
| Constitution III: "MUST NOT depend on [a target configuration file]" (`.specify/memory/constitution.md:590-594`) | Amendment 9.0.0 (section 9) | — |

---

## 2. The file

### 2.1 Location and identity

- FR-2.1. The file is `.autonomous.toml` at the root of the target repository. It is tracked by the
  target's version control.
- FR-2.2. The file starts with `version = 1`. Any other value, or a missing `version`, is a
  violation.
- FR-2.3. The file contains no secret. A key named like a credential (`token`, `password`,
  `secret`, `token_env`, …) is refused as an unknown key; the file never names a host variable.

### 2.2 Shape

Illustrative example (the schema below is normative, the example is not):

```toml
version = 1

[image]
apt   = ["libpq-dev", "pkg-config"]
setup = ["corepack enable"]

[[image.manager]]
name    = "mise"
install = ["curl -fsSL https://mise.run | MISE_VERSION=v2026.11.3 MISE_INSTALL_PATH=/usr/local/bin/mise sh"]
files   = ["mise.toml"]
run     = ["mise install"]
path    = ["/opt/toolchain/mise/shims"]
env     = { MISE_DATA_DIR = "/opt/toolchain/mise" }

[image.capabilities]
web     = { playwright = "1.49.1" }
desktop = false
android = false
docker  = true

[[volume]]
name = "go-cache"
path = "/home/autonomous/go"
env  = { GOPATH = "/home/autonomous/go" }

[[registry]]
name      = "internal-npm"
ecosystem = "npm"
url       = "https://npm.example.internal/"
scope     = "@example"

[run]
plan_stack = ["Go 1.23, standard library only"]

[run.models]
implement = "opus"

[run.analyze]
auto_remediation_threshold = "high"
```

### 2.3 Schema

| Key | Type | Required | Meaning |
|---|---|---|---|
| `version` | integer | yes | Schema version. Only `1`. |
| `image.apt` | list of package names | no | System packages installed in the target layer. Same name grammar as today's `--apt` (`scripts/autonomous:122-130`). |
| `image.setup` | list of single-line strings | no | Shell commands run in order at image build, after managers. The escape hatch for anything the typed keys do not cover. |
| `image.manager[]` | array of tables | no | Toolchain managers. Zero or more. See 2.4. |
| `image.capabilities.web` | `false` or table `{ playwright = "<exact version>" }` | no | Browsers for end-to-end tests, at the declared version. |
| `image.capabilities.desktop` | boolean | no | Virtual display stack. |
| `image.capabilities.android` | boolean | no | Android SDK, emulator and one system image. |
| `image.capabilities.docker` | boolean | no | Container client in the image and the engine sidecar at start (feature 046). |
| `volume[]` | array of tables | no | Named volumes. Keys `name`, `path`, `env`, `path_dirs`, exactly as feature 041 (`scripts/volumes.py:162`). |
| `registry[]` | array of tables | no | Private package registries. Keys `name`, `ecosystem`, `url`, optional `scope`. See section 7. |
| `run.*` | tables | no | Per-target defaults of run settings. See 2.5. |

Every capability defaults to off. A file with only `version = 1` is valid and yields the base image
unchanged.

### 2.4 Toolchain managers

A manager entry describes, in the file's own words, one tool that installs other tools. The
orchestrator does not know any manager by name.

| Key | Type | Required | Meaning |
|---|---|---|---|
| `name` | string, `^[a-z0-9][a-z0-9-]*$`, unique | yes | Label used in messages and in the build log. Carries no behaviour. |
| `install` | list of single-line strings | yes | Commands that install the manager itself. |
| `files` | list of repository-relative paths | no | Target files the manager reads to decide what to install. Copied into the build, in place, before `run`. |
| `run` | list of single-line strings | yes | Commands that make the manager install the tools. Executed in a directory that holds the copied `files` at their repository-relative paths. |
| `path` | list of absolute paths | no | Directories prepended to `PATH` for later build steps and for every session. |
| `env` | table of strings | no | Variables exported to later build steps and to every session. |

- FR-2.4. `files` entries are relative, normalized, stay inside the repository, and name regular
  files that exist in the checkout. A missing file is a violation, reported before any build.
- FR-2.5. `env` names in a manager entry follow the reserved-variable rules of feature 041
  (`scripts/volumes.py:22-57`). One variable is set by at most one entry across managers and volumes.
- FR-2.6. Tool versions are stated in the manager's own files. The schema has no key that lists a
  tool and a version.
- FR-2.7. A manager's installed tools are readable and executable by any non-root user (published
  images run under any host UID/GID, feature 050). A `path` entry that is inside a declared volume's
  `path`, or contains one, is a violation: a mounted volume would hide the installed tools.

### 2.5 Run-setting defaults

`[run]` holds defaults that are properties of the target, not of one run.

| Table / key | Today's setting |
|---|---|
| `run.plan_stack` | `plan_stack` (`AUTONOMOUS_PLAN_STACK`) |
| `run.models.<phase>` | per-phase model alias, the eight routed phases |
| `run.analyze.auto_remediation`, `.auto_remediation_threshold`, `.auto_remediation_attempt_limit`, `.auto_remediation_model`, `.auto_remediation_exhaustion_policy` | the auto-remediation settings (features 017, 021) |
| `run.clarify.interactive`, `.answer_timeout_s`, `.max_rounds` | the interactive-clarify settings (feature 029) |
| `run.limits.phase_timeout_min`, `.implement_chunk_timeout_per_task_min`, `.implement_max_turns` | the phase and implement limits |

- FR-2.8. Each value is validated with the same rules as its run option. An invalid value is a
  violation at start, not at the phase that would use it.
- FR-2.9. `pr_base` and `pr_remote` are not keys of the file.

### 2.6 Validation

- FR-2.10. The file is parsed and validated on the host, before any image, container, network,
  volume or store record is created.
- FR-2.11. Unknown tables or keys, wrong types, multi-line command strings, and every rule above
  are violations. One start reports all violations, each naming its key, and exits with the
  validation exit code (2, as feature 041).
- FR-2.12. The orchestrator inside the container receives the resolved configuration as structured
  data from the wrapper, not the TOML text. The Elixir application gains no TOML dependency.

---

## 3. Minimal base image

### 3.1 Contents

- FR-3.1. The published base contains exactly: the orchestrator release; git; the GitHub CLI; the
  coding-agent CLI and the runtime it needs; a Python 3 interpreter (entrypoint steps use it);
  the SSH client with the pinned GitHub host keys; the account-identity support of feature 050;
  the committed default package list (`scripts/apt/base-packages`: `build-essential`, `make`).
- FR-3.2. The base contains no browser, no display stack, no Android SDK, no container client, no
  `sudo`, and no toolchain manager. `mise` remains only in the orchestrator's own `toolchain` and
  `dev` stages, where it installs the orchestrator's Erlang and Elixir.
- FR-3.3. The base sets none of the capability variables that today are unconditional
  (`PLAYWRIGHT_BROWSERS_PATH`, `PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD`, `NODE_PATH`, `ANDROID_HOME`).
  A capability's variables arrive with its recipe.
- FR-3.4. Adding a package to the base still requires that most targets need it
  (`scripts/apt/base-packages:5-7`). Anything else belongs in a target's file.

### 3.2 CI and publishing

- FR-3.5. CI builds and publishes two images, as today: the release base and the engine sidecar.
  There is one flavor and no build argument that varies content.
- FR-3.6. The runtime check on the published base keeps `start`, `entrypoint`, `identity`,
  `worktree`, `stop`. The `browsers`, `display` and `viewer` steps leave it.
- FR-3.7. CI builds, and does not publish, one **fixture target image** from a committed fixture
  file that turns on every capability and declares one manager, one system package and one setup
  step. The removed `browsers`, `display` and `viewer` checks run against that image. This is the
  proof that capability recipes still build on the current base.
- FR-3.8. The publish summary reports the size of each published image, as today, so the reduction
  is observable release over release.
- FR-3.9. The image label `dev.autonomous.variants` is removed or published empty. The wrapper does
  not read it.

---

## 4. Per-target image

### 4.1 Build

- FR-4.1. On every start (`shell`, `console`, `release`) and on `init`'s proof step, the wrapper
  computes the target image tag and builds the image when no image with that tag exists.
- FR-4.2. The target image is the base plus layers in this fixed order: capabilities, system
  packages, managers (each: `install`, copy `files`, `run`, then `path`/`env`), setup steps. The
  order puts what changes least first, so a new setup step does not reinstall toolchains.
- FR-4.3. The build context holds the declared manager `files` and nothing else from the target.
- FR-4.4. The base is whatever the start would have used: a published reference with
  `release --published <ref>`, or the locally built `dev` or `release` image otherwise. One
  mechanism serves the three shapes.
- FR-4.5. Capability recipes are owned by the orchestrator and versioned with it. A recipe takes
  only the parameters the schema allows (`web` takes the Playwright version). The file cannot
  alter a recipe.
- FR-4.6. `docker = true` adds the container client to the image and makes every start bring up
  the engine sidecar. `android = true` adds the device access the emulator needs at start.
  `desktop = true` is required for `--viewer`; without it `--viewer` is refused.
- FR-4.7. The agent CLI in the base keeps working when a manager installs another version of the
  runtime the CLI itself uses. A manager's `path` precedes the base `PATH` for sessions, and the
  CLI does not resolve its own runtime through that `PATH`.

### 4.2 Identity of an image

- FR-4.8. The tag is `autonomous-target-<segment>:<hash>`. `<segment>` is the existing instance
  segment (`Instance.derive/3`). `<hash>` is computed from: the digest of the base image, the
  normalized `[image]` table, the content of every declared manager file, and the content of the
  capability recipes in use.
- FR-4.9. Changes to `[run]`, `[[volume]]` and `[[registry]]` do not change the hash. A version
  bump in a declared manager file does.
- FR-4.10. The start prints one line with the tag and whether the image was reused or built. When
  it builds, the line names what changed against the previous image of the segment (base, packages,
  manager files, setup, capabilities).
- FR-4.11. After a successful build the wrapper removes the segment's other target images that no
  running instance uses. `stop --purge` removes all of them.

### 4.3 Build failure

- FR-4.12. A failed build refuses the start with a dedicated exit code. The message names the
  failing step (capability, package, manager name and command, or setup command) and shows the end
  of the build output. No container, network or volume is created; no store record is written.
- FR-4.13. Builds of different targets may run at the same time. Two starts of the same target
  serialize on the existing per-target lock or yield one build and one reuse.

### 4.4 Trust

- FR-4.14. `install`, `run` and `setup` commands execute only inside the image build: no host
  path is mounted, and no credential is present except the registry tokens of section 7, delivered
  as build secrets.
- FR-4.15. The file is read from the operator's checkout. A session's edit of the file in a feature
  worktree has no effect on the running container or on later features of the same run.

---

## 5. `init`: the agent generates the file

- FR-5.1. **The file is generated by an agent.** The orchestrator contains no code that detects or
  infers a target's toolchains, packages, capabilities, volumes or registries. Its deterministic
  parts are validation and the proof build. The prompt and the schema are the agent's whole
  contract.
- FR-5.2. `scripts/autonomous init --target <repo>` starts one agent session on the base image,
  in a dedicated worktree of the target on a dedicated branch.
- FR-5.3. The agent reads the repository (manager files, CI workflows, compose files, dependency
  manifests, container recipes, documentation) and decides every value of the file: which managers
  exist and how each is installed and run, system packages, capabilities, setup steps, volumes for
  caches, registries, and run defaults it can justify.
- FR-5.4. The prompt instructs the agent to state only what the repository states (an exact
  version comes from a repository file, never from a guess), to prefer a manager's own files over
  setup steps, and to leave a key out when the repository gives no evidence for it.
- FR-5.5. After the session, deterministic checks run in this order: the worktree changed only
  `.autonomous.toml`; the file validates (section 2.6); the target image builds (section 4).
- FR-5.6. When a check fails, the violation text or the failing build step and output go back to
  the agent for exactly one retry. A second failure ends `init` with the failure shown and nothing
  published; the worktree is kept for inspection.
- FR-5.7. On success the file is committed on the branch and a pull request is opened against the
  target. The pull request body carries the agent's rationale per section (what evidence led to each
  manager, package, capability and volume), written for the human reviewer.
- FR-5.8. `init` refuses, before any session, when the file already exists in the checkout or on
  the base branch, and when the pull-request credential is missing (the preflight of feature 048).
- FR-5.9. `init` creates no run record and releases no feature. Its session is recorded like every
  other session (feature 040) and is reachable from the console.
- FR-5.10. Later changes to the file are made by hand or by a feature session editing the file in
  its branch. There is no regenerate command and no drift heuristic.
- FR-5.11. `init` is exempt from FR-6.1: it is the one command that runs a session for a target
  that has no file.

---

## 6. Run-time behaviour

### 6.1 Refusal without the file

- FR-6.1. `shell`, `console` and `release` refuse a target whose checkout has no `.autonomous.toml`,
  with a dedicated exit code and a message that names `init`. Nothing is created.
- FR-6.2. `init`, `build`, `stop`, `port`, `viewer`, `remote`, `rpc` and `reset-cache` do not
  require the file.

### 6.2 Reading the file

- FR-6.3. The wrapper reads the file from the working tree of the `--target` checkout at every
  start. Uncommitted edits apply; this is how an operator tries a change.
- FR-6.4. When the file, or a declared manager file, differs from its committed version, the start
  prints one warning naming the file. The start proceeds.
- FR-6.5. The configuration in effect is fixed for the life of the container. A change takes
  effect at the next start. `continue_run/1` and `resume/2` inside a running container use the
  container's configuration; an operator who changed the file restarts the container first.

### 6.3 Missing dependency during a run

- FR-6.6. Sessions run without root. The implement, converge and remediation prompts state that
  the environment is fixed by `.autonomous.toml`, that a session does not install system packages
  or toolchains by hand, and that a session that needs one states the missing dependency by name.
- FR-6.7. A feature that cannot proceed for a missing dependency ends in a non-done terminal state
  whose reason names the dependency. For a backlog feature this parks the run like any other
  non-done terminal (the `stopped_by` rule). The operator edits the file, restarts, and continues.
- FR-6.8. When a feature itself changes the environment (a new tool, a version bump in a manager
  file, a new system package), the session edits `.autonomous.toml` or the manager file in its
  branch, and the pull request body says that the change takes effect after merge and restart.

### 6.4 Run-setting precedence

- FR-6.9. A run setting resolves in this order: explicit run option; on resume or continue, the
  value recorded with the run; the file's `[run]` value; the built-in default. This inserts one
  level into today's order (`RunContext`, `lib/autonomous/run_context.ex:153-177`).
- FR-6.10. A model edited live on the Configuration page wins over the file for the life of that
  container, as it wins over the default today.

### 6.5 Volumes

- FR-6.11. `[[volume]]` entries behave exactly as feature 041 declarations: labelled named
  volumes, ownership prepared before start, variables and `PATH` prefix applied to agent services,
  `reset-cache --volume`, `stop --purge`. Only the source of the declaration changes.
- FR-6.12. `scripts/autonomous volumes --target <repo>` still shows declared volumes, their
  presence and leftovers.

### 6.6 Operator surface

- FR-6.13. The Configuration page shows the declared environment (target image tag, managers,
  system packages, capabilities, setup step count, volumes, registries by name) and, for each run
  setting, where its value came from (run option, recorded, file, default). The "agent root" row
  is removed.
- FR-6.14. Refusals are rendered by `Report.format_reason/1` like every other refusal reason.

---

## 7. Private registries

- FR-7.1. A `[[registry]]` entry declares `name`, `ecosystem`, `url` and an optional `scope`. It
  declares no credential.
- FR-7.2. The token for a registry named `<name>` comes from the host variable
  `AUTONOMOUS_REGISTRY_TOKEN_<NAME>` (name upper-cased, `-` replaced by `_`).
- FR-7.3. A declared registry whose token variable is unset refuses the start before any build,
  naming the variable.
- FR-7.4. During the image build, tokens are available to manager and setup commands as build
  secrets. No token is written into an image layer, the build log, the store, a transcript or a
  conversation file.
- FR-7.5. Tokens never reach the engine sidecar.

Delivery of registry tokens to sessions is an open decision (section 11, O3).

---

## 8. Migration and removals

There is no released user of the removed pieces outside the team. The cut is hard: one release
removes the old surfaces and introduces the file.

- FR-8.1. Each retired surface is refused where it can still be supplied, naming its replacement
  (constitution Principle II, retired-settings rule): the flags `--web`, `--desktop`, `--android`,
  `--apt`, `--agent-root`, `--docker`; the variables `AUTONOMOUS_PLAN_STACK` and
  `PLAYWRIGHT_VERSION`; `volumes --init`.
- FR-8.2. A host `volumes.toml` found for the target's segment refuses the start with a message
  that says to move its entries into `[[volume]]` and delete the host file. Existing named volumes
  keep their names and labels, so no cached data is lost.
- FR-8.3. Records written before this change that mention agent root still load and render.
- FR-8.4. The following are rewritten: `docs/container.md` (system packages, volumes, published
  images, testing capabilities, Android), `docs/runbook.md`, `docs/enforcement.md`, `CLAUDE.md`,
  `.env.example`.
- FR-8.5. The store schema does not change, unless the feature spec for FR-6.13 decides to record
  the image tag with the run (open decision O8).

---

## 9. Constitution amendment (9.0.0)

Principle III today (`.specify/memory/constitution.md:590-594`):

> there is no target-repo pack. The orchestrator MUST NOT write any configuration file into a
> target repo or its worktrees, and MUST NOT depend on one

Proposed replacement:

> A target declares its environment and its run defaults in one tracked file, `.autonomous.toml`.
> The orchestrator MUST read that file only from the operator's checkout, never from a feature
> worktree, and MUST refuse to start a target that has none. The orchestrator MUST NOT write the
> file, or any other configuration file, into a target or its worktrees, with one exception: the
> operator-invoked `init` command MAY propose the file as a pull request. Session permissions and
> shell timeouts still travel on the session request itself and are not configurable from the file.

Two more edits follow from the removals: the passages that describe agent root, and the Development
Workflow sentence that "the orchestrator adds no file of its own" to a worktree, which gains the
same `init` exception. The bump is major because a MUST is reversed.

---

## 10. Pros, cons, verdict

**Pros**

- One place, tracked and reviewed with the code, states what a target needs.
- The published image shrinks to what every target uses; heavy capabilities are paid only by the
  targets that declare them.
- Every operator on a published image can add a package, a toolchain or Android. Today none can.
- Tool versions have one source: the files developers already maintain.
- Six build flags, the fixed flavor, agent root, a host-only file and two environment variables
  disappear. One mechanism (the generated target layer) and one file replace them.
- No inference code to maintain: an agent does the one-time reading, a human reviews the result.
- Environments are reproducible: same base digest, same file, same manager files, same image.

**Cons**

- The first start of a target, and every start after an environment change, pays a local build.
  Browsers and Android make that build long.
- Every target needs the file merged before its first run; there is no zero-setup path.
- A feature cannot use a tool it introduces until the file change reaches the operator's checkout
  and the container restarts. Agent root, which covered this case mid-run, is gone.
- Free-form `install`, `run` and `setup` commands are not validated beyond their shape. A wrong
  command is found at build time, not at validation time.
- `init` depends on agent judgment; a poor first file costs a review round.
- Constitution major bump.
- Target images accumulate on operator disks; pruning (FR-4.11) bounds it per segment only.

**Verdict**

Go. The change removes more mechanisms than it adds and closes the gap that today has no supported
answer on published images. The accepted costs are the local build time and the loss of mid-run
self-repair; both are the price of an environment that is declared once and is the same for every
operator.

---

## 11. Open decisions

Each has a recommendation; none blocks the wave breakdown.

| # | Question | Recommendation |
|---|---|---|
| O1 | Do `install`, `run` and `setup` commands run as root or as the image user? | Root. It is an image build with the trust of a container recipe; FR-2.7 already requires the result to be usable by any user. |
| O2 | Does a start ask for confirmation when `setup`, `install` or `apt` changed since the last built image? | No prompt; the printed line of FR-4.10 is enough. A prompt would break scripted starts. |
| O3 | Do sessions receive registry tokens? They need them to install dependencies; publishing credentials, by contrast, never reach a session. | Yes, to sessions only, masked in every record by the existing credential mask. Without them a private-registry target cannot run its own install. |
| O4 | How does a session signal a missing dependency (FR-6.7)? | Decide in the feature spec. Prefer reusing an existing gate and reason shape over a new marker. |
| O5 | What happens to the unmerged branch `origin/052-host-launcher-preflight` (host launcher, container-removal direction)? | Close it. This document keeps the container as the boundary. |
| O6 | Does the `dev` shape (`shell`, `console`, compiled from source) use the same target layer? | Yes (FR-4.4). One mechanism; orchestrator developers get the target's environment too. |
| O7 | Where do capability recipes live, and can an operator override the Android system image or browser set? | In the orchestrator source, no override in version 1. Add parameters only on a real need. |
| O8 | Is the target image tag recorded with the run? | Yes if it costs no schema change (a run annotation); otherwise print it at start and show it live on the Configuration page only. |
| O9 | Should `init` also run on a target that already has the file, to propose an update? | No in version 1 (FR-5.8, FR-5.10). |
| O10 | Should validation warn when a manager file exists in the repository but no manager entry names it? | No. That is inference; FR-5.1 keeps it out of the orchestrator. |

### Suggested wave order for the breakdown

1. File parsing and validation, target layer build, refusal without the file (sections 2, 4, 6.1, 6.2).
2. Minimal base in CI, capability recipes, fixture target image (section 3, FR-4.5, FR-4.6).
3. Volumes and run-setting defaults move into the file (sections 2.5, 6.4, 6.5), registries (section 7).
4. `init` (section 5).
5. Removals, retired-surface refusals, documentation, constitution amendment (sections 8, 9).

Waves 1 and 2 can land with the old flags still present; wave 5 removes them once a real target has
run from its file.

---

## Glossary

| Term | Meaning |
|---|---|
| Base image | The one image CI publishes: orchestrator plus what every session needs. |
| Target | A repository the orchestrator runs against. |
| Target image | The base plus the layers generated from one target's file. Built locally. |
| The file | `.autonomous.toml` at the target root. |
| Manager | A tool that installs other tools at declared versions (toolchain manager). Declared free-form in the file. |
| Manager file | A target file a manager reads to decide what to install. |
| Capability | A heavy, orchestrator-owned addition to the image, switched on by the file: web, desktop, android, docker. |
| Setup step | A shell command run at image build, declared in the file. |
| Segment | The existing per-target identifier that names instances, volumes and now target images. |
| Operator checkout | The working copy passed as `--target`. The only place the file is read from. |
