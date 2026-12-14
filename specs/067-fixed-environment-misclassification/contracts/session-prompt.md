# Contract: fixed-environment note (revised) and capability note

Covers FR-001–FR-008, FR-011, SC-003. Supersedes §2 of
`specs/063-fixed-environment-agent-root-removal/contracts/session-prompt.md`; §1 placement and the
063 guarantees stay.

## 1. Placement

| Builder | Phases | Blocks, in order |
|---------|--------|------------------|
| `PhaseRequest.build/3` | `:implement` (every scope), `:converge` | … scope/headless → **fixed environment** → **capabilities** (if any on) → container engine (if advertised) → attachments → issue → resume → clarify answers → background retry |
| `PhaseRequest.build_remediation/3` | pre-phase remediation, analyze auto-remediation | remediation prompt → **fixed environment** → **capabilities** (if any on) → attachments → issue |

New option on both builders: `:capabilities` — `%DeclaredEnvironment.Capabilities{} | nil`, default
`Capability.declared/0`. `nil` or all-off ⇒ no capability block. Other phases never get it.

## 2. `priv/prompts/fixed_environment.md` (normative content; wording may be polished)

```markdown
## Environment

The environment of this session is fixed: the system packages, toolchains and declared capabilities
that the target's `.autonomous.toml` declares (`image.apt`, `image.setup`, `image.manager`,
`image.capabilities`) and the image built from it.

- Do not install system packages or toolchains by hand: no `apt-get`, no `sudo`, no installer
  scripts, no global toolchain installs. This session has no privilege for it, and nothing
  installed here would last.
- The project's own dependencies are not the environment. A fresh worktree has none installed
  (`node_modules`, `deps`, a virtualenv, vendored packages): install them into the worktree from the
  project's committed manifest and lockfile with the project's package manager. That is ordinary build
  work, never a missing dependency. If your task needs a new project package, add it to the manifest and
  lockfile and commit both in this branch; do not install a project package that is not recorded there.
- If a project install fails because a system library or toolchain is absent, the missing dependency is
  that system library or toolchain: name it, not the project package.
- Before you conclude a tool is missing, look where the image puts it (see Capabilities, when present),
  not only at the tool's default location.
- If the work cannot proceed because a dependency is missing, stop. Append this section to this
  feature's `spec.md`, one bullet per missing dependency, the name in backticks, then end the
  session:

      ## NEEDS HUMAN

      - `<dependency>` — <what needs it>

- If this feature's `spec.md` already has a `## NEEDS HUMAN` section that lists missing
  dependencies, check each one first, at the location the image advertises for it. If every one is
  now present, delete the whole section and continue. If any is still missing, leave the section as it
  is and end the session.
- If your task is to change the environment (a new tool, a version bump, a new system package, a
  capability), edit `.autonomous.toml` or the manager file in this branch, never the running container.
  The change takes effect only after the pull request is merged and the container is restarted; this
  session keeps the current environment. Do not stop for a dependency your own task adds.
```

## 3. `priv/prompts/capabilities.md` + generated bullets (`CapabilityNote.render/2`)

Header (file):

```markdown
## Capabilities

This image was built with the capabilities below. Each lives where the image puts it; use these
locations rather than the tool's default. A capability not listed here is not in this image: if the
work needs it, name it in `## NEEDS HUMAN` with the key that adds it (`image.capabilities.<name>`).
```

Bullets (generated, registry order, only the ones on; values from `Autonomous.Capability`):

- **web** — "`web`: Playwright <version> with Chromium, Firefox and WebKit. Browsers are in
  `PLAYWRIGHT_BROWSERS_PATH` (`/opt/ms-playwright`); automatic browser download is off
  (`PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1`), so do not run a browser install. The global package is on
  `NODE_PATH` (`/usr/lib/node_modules`). The project's Playwright package must pin exactly <version>; if
  it pins another version, change the project's pin, or name `image.capabilities.web.playwright` (with
  both versions) in `## NEEDS HUMAN`."
- **desktop** — "`desktop`: a virtual X display stack (Xvfb, `xvfb-run`, x11vnc, noVNC). Use `DISPLAY`
  when it is set, otherwise `xvfb-run`."
- **android** — "`android`: the Android SDK in `ANDROID_HOME` / `ANDROID_SDK_ROOT` (`/opt/android`), AVDs
  in `ANDROID_AVD_HOME` (`/opt/android/avd`); `adb`, `sdkmanager` and `emulator` are on `PATH`
  (`/opt/android/cmdline-tools/latest/bin`, `/opt/android/platform-tools`, `/opt/android/emulator`)."
- **docker** — two forms, chosen by `:engine_note?` (FR-007):
  - container-engine note follows (`engine_note?: true`, `:implement`/`:converge` with the engine
    advertised): "`docker`: a container engine is available; how to reach and use it is in the
    container-engine note below." Nothing else: `DOCKER_HOST`, `compose`, `buildx`, mounts, ports and
    cleanup are stated only in `container_engine.md`.
  - no container-engine note (`engine_note?: false`, remediation builders): "`docker`: the `docker`
    client with `compose` and `buildx`; the engine is reached through `DOCKER_HOST`."

Single source (FR-006): every **registry value** in a bullet — each variable name and value of the
`Capability` row and each `path_suffix` directory — is interpolated from `Autonomous.Capability`, never
typed into the template; the parity test guards those values. The remaining words of a bullet are
template prose, not registry data: tool names (Chromium, Xvfb, `adb`, …) and runtime facts the recipe
does not set as image variables (`DISPLAY`, `xvfb-run`, `DOCKER_HOST`). Those are guarded by the
per-bullet assertions in §4, not by the parity test. A recipe that later advertises one of them as a
variable moves it into the interpolated part.

## 4. Guarantees (tested)

- Every `:implement`/`:converge`/remediation prompt carries the revised fixed-environment statements:
  063's four plus project-deps allowed, manifest+lockfile recorded, name the system dependency, look at
  advertised location, resume check at advertised location.
- No prompt contains `sudo apt-get install`, `agent root`, `AUTONOMOUS_AGENT_ROOT` (063).
- For each of the 16 capability combinations: the prompt names exactly the capabilities on (header
  present iff ≥1), each bullet names every variable of its `Capability` row (SC-003).
- `:capabilities` `nil` / all-off / malformed-env ⇒ prompt equals the same build with the capability
  feature removed (FR-011; byte compare against a build with `capabilities: nil`).
- Docker on + engine advertised ⇒ "Bind-mount", "reserved" and `DOCKER_HOST` each occur exactly once in
  the prompt (only in the engine note), and the docker bullet points to that note (FR-007).
- Docker on, remediation builder (no engine note) ⇒ the docker bullet names `DOCKER_HOST` once.
- Desktop bullet names `DISPLAY` and `xvfb-run`; web bullet names `PLAYWRIGHT_BROWSERS_PATH`,
  `PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD`, `NODE_PATH` with their registry values (prose vs. registry split, §3).
- Prompts of specify, clarify, plan, tasks, analyze, describe, init: byte-identical to pre-067.
- `prompt_terms_coverage_test` / `harness_name_guard_test` stay green (no harness literal added).
