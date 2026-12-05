# Minimal base image and per-target image — Wave Breakdown

## Summary

CI stops publishing one heavy image for every target and publishes a minimal base instead. Each
target repository tracks one `.autonomous.toml` that declares its toolchain managers, system
packages, capabilities, setup steps, volumes, registries and run defaults; `scripts/autonomous`
builds the target's image from that file, locally. An agent session (`init`) generates the first
file and proposes it as a pull request.

## Sources

| Source | Waves | Covers |
|---|---|---|
| [Minimal base image and per-target image from autonomous toml.md](../Minimal%20base%20image%20and%20per-target%20image%20from%20autonomous%20toml.md) | 001–005 | Draft macro specification, 2026-11-20, baseline `main@03f4f7d` |

## Wave sequence

### 001 — MVP

The smallest coherent product: a target declares packages, managers and setup steps in a tracked
file, the start validates it, builds the target's image from it, and the console shows what was
built. An operator writes the file by hand. Capabilities, volumes and run settings still come from
where they come from today, and the old build flags still work. The constitution is amended here,
in the first file, because every later slice depends on reading a target file.

1. [001 — Target file and start refusal](001-mvp/001-target-file-and-start-refusal.md) — schema v1 (`[image]`), host validation, refusal without the file, constitution 9.0.0
2. [002 — Target image build](001-mvp/002-target-image-build.md) — generated layers, tag by segment and hash, reuse, failure, pruning
3. [003 — Declared environment in the console](001-mvp/003-declared-environment-in-console.md) — resolved configuration delivered to the container and shown on the Configuration page

### 002 — Minimal base

Capabilities move from the shared image into the target image, CI proves the recipes on a fixture,
and only then the published image is stripped. It comes second because it delivers the size
reduction and makes Android, browsers and the engine available on published images; it needs the
target image build of wave 001.

1. [001 — Capabilities in the target image](002-minimal-base/001-capabilities-in-target-image.md) — `[image.capabilities]`, orchestrator-owned recipes, sidecar and viewer follow the file
2. [002 — Fixture target image in CI](002-minimal-base/002-fixture-target-image-in-ci.md) — CI builds one unpublished target image with everything on and checks it
3. [003 — Minimal published base](002-minimal-base/003-minimal-published-base.md) — published flavor reduced to what every target uses

### 003 — Target settings

The remaining per-target configuration moves into the file: volumes, run-setting defaults and
private registries. Each slice is independent of the other two. It comes after the base work
because nothing here blocks a target from running, and before `init` so the agent can write a
complete file.

1. [001 — Volumes in the target file](003-target-settings/001-volumes-in-target-file.md) — `[[volume]]` replaces the host-only declaration
2. [002 — Run defaults in the target file](003-target-settings/002-run-defaults-in-target-file.md) — `[run]` tables, precedence, value source in the console
3. [003 — Private registries](003-target-settings/003-private-registries.md) — `[[registry]]`, tokens from host variables as build secrets

### 004 — Init

The agent-executed generation of the file. It comes after the schema is complete so the agent's
contract does not change under it; until then operators write the file by hand.

1. [001 — Init generates the target file](004-init/001-init-generates-target-file.md) — one agent session, deterministic checks, one retry, committed branch
2. [002 — Init opens a pull request](004-init/002-init-opens-pull-request.md) — credential preflight, push, pull request with per-section rationale

### 005 — Removals

The old surfaces go once the file covers everything and at least one real target has run from it:
agent root first, then the build flags and the base-stage blocks that served them, with the
documentation rewrite.

1. [001 — Fixed environment and agent root removal](005-removals/001-fixed-environment-and-agent-root-removal.md) — missing-dependency path replaces passwordless `sudo`
2. [002 — Retire build flags](005-removals/002-retire-build-flags.md) — flags refused naming their file keys, base stage cleaned, docs rewritten

## How to use this folder

Work through waves in order, and files in order within a wave. Open a file, copy the block under **Prompt**, and paste it after `/speckit.specify`. Each wave is shippable on its own — finish one before starting the next.

With the orchestrator: one run per wave folder, `Autonomous.run(package: "001-mvp")`, then the next.

## Coverage map

### Minimal base image and per-target image from autonomous toml.md

| Source section | Covered by |
|---|---|
| § 1.1 What hurts today | Not sliced — problem statement |
| § 1.2 Goals | Not sliced — goals, realised by all waves |
| § 1.3 Non-goals | Not sliced — scope limits, restated in the scope boundaries |
| § 1.4 Decisions taken | Not sliced — decision record, each decision applied in the slice it governs |
| § 1.5 What exists, what replaces it, what is deleted | 005-removals/002-retire-build-flags.md |
| § 2.1 Location and identity | 001-mvp/001-target-file-and-start-refusal.md |
| § 2.2 Shape | 001-mvp/001-target-file-and-start-refusal.md |
| § 2.3 Schema | 001-mvp/001-target-file-and-start-refusal.md (`image.apt`, `image.setup`, managers); 002-minimal-base/001-capabilities-in-target-image.md (capabilities); 003-target-settings/001, 002, 003 (`volume`, `run`, `registry`) |
| § 2.4 Toolchain managers | 001-mvp/001-target-file-and-start-refusal.md (schema); 001-mvp/002-target-image-build.md (build, any-user rule); 003-target-settings/001-volumes-in-target-file.md (overlap with volumes) |
| § 2.5 Run-setting defaults | 003-target-settings/002-run-defaults-in-target-file.md |
| § 2.6 Validation | 001-mvp/001-target-file-and-start-refusal.md; 001-mvp/003-declared-environment-in-console.md (structured data to the container) |
| § 3.1 Contents | 002-minimal-base/003-minimal-published-base.md; 005-removals/002-retire-build-flags.md (local base, unconditional variables) |
| § 3.2 CI and publishing | 002-minimal-base/002-fixture-target-image-in-ci.md (fixture image); 002-minimal-base/003-minimal-published-base.md (the rest) |
| § 4.1 Build | 001-mvp/002-target-image-build.md; 002-minimal-base/001-capabilities-in-target-image.md (recipes, sidecar, viewer, Android) |
| § 4.2 Identity of an image | 001-mvp/002-target-image-build.md; 002-minimal-base/001-capabilities-in-target-image.md (recipes in the hash) |
| § 4.3 Build failure | 001-mvp/002-target-image-build.md |
| § 4.4 Trust | 001-mvp/002-target-image-build.md; 003-target-settings/003-private-registries.md (build secrets) |
| § 5 `init`: the agent generates the file | 004-init/001-init-generates-target-file.md; 004-init/002-init-opens-pull-request.md (pull request, credential preflight) |
| § 6.1 Refusal without the file | 001-mvp/001-target-file-and-start-refusal.md |
| § 6.2 Reading the file | 001-mvp/001-target-file-and-start-refusal.md; 001-mvp/003-declared-environment-in-console.md (fixed for the container's life) |
| § 6.3 Missing dependency during a run | 005-removals/001-fixed-environment-and-agent-root-removal.md |
| § 6.4 Run-setting precedence | 003-target-settings/002-run-defaults-in-target-file.md |
| § 6.5 Volumes | 003-target-settings/001-volumes-in-target-file.md |
| § 6.6 Operator surface | 001-mvp/003-declared-environment-in-console.md; 003-target-settings/002-run-defaults-in-target-file.md (value source); 005-removals/001-fixed-environment-and-agent-root-removal.md (agent-root row) |
| § 7 Private registries | 003-target-settings/003-private-registries.md |
| § 8 Migration and removals | 003-target-settings/001-volumes-in-target-file.md (host `volumes.toml`, `volumes --init`); 003-target-settings/002-run-defaults-in-target-file.md (`AUTONOMOUS_PLAN_STACK`); 005-removals/001 (agent root, old records); 005-removals/002 (flags, documentation) |
| § 9 Constitution amendment (9.0.0) | 001-mvp/001-target-file-and-start-refusal.md (Principle III wording); 005-removals/001-fixed-environment-and-agent-root-removal.md (agent-root passages) |
| § 10 Pros, cons, verdict | Not sliced — rationale |
| § 11 Open decisions | Not sliced — each surfaced under **Open questions** in the file it gates; see below |
| § 11 Suggested wave order for the breakdown | Not sliced — followed by this breakdown |
| Glossary | Not sliced — reference material; its terms are used verbatim in the prompts |

## Open questions

1. O1, commands as root or image user → 001-mvp/002-target-image-build.md.
2. O8, image tag recorded with the run → 001-mvp/002-target-image-build.md.
3. Exit code numbers for "no target file" and "target image build failed" → 001-mvp/001, 001-mvp/002.
4. O7, parameters for capability recipes → 002-minimal-base/001-capabilities-in-target-image.md.
5. Android capability on the hosted CI runner → 002-minimal-base/002-fixture-target-image-in-ci.md.
6. O3, registry tokens delivered to sessions → 003-target-settings/003-private-registries.md.
7. O4, how a session signals a missing dependency → 005-removals/001-fixed-environment-and-agent-root-removal.md.
8. O2 (no confirmation prompt), O6 (dev shape uses the same layer), O9 (no regenerate), O10 (no inference warning): the recommendation is applied in the prompts; nothing gated.
9. O5, fate of `origin/052-host-launcher-preflight`: gates no file; a repository housekeeping decision.
