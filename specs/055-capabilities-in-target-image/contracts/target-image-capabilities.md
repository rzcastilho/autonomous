# Contract: capability layers and the engine image in `target_image.py`

Extends `specs/053-target-image-build/contracts/target-image.md`. Everything not listed
here is unchanged: argv of the target build, lock, log path, step-line format, the
40-line failure block and exit codes 0/1/2/84.

## `ensure` — hash and tag

Normative inputs: [data-model.md § Plan inputs](../data-model.md#plan-inputs-target_imagepy-extends-053).

- `capabilities` is stripped from `image` before hashing. The `capabilities` input key
  exists only when at least one capability is on.
- `G` stays `1`. A file without the table, or with every capability `false`, yields the
  053 tag for the same base and file (SC-004).
- A recipe that is not in use is never read.

## `ensure` — Dockerfile

Recipes are emitted after `RUN mkdir -p …` and before `packages:`, in the order `web`,
`desktop`, `android`, `docker`. Per recipe in use:

```dockerfile
ENV PLAYWRIGHT_BROWSERS_PATH="/opt/ms-playwright" PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD="1" NODE_PATH="/usr/lib/node_modules"
RUN ["/usr/bin/env","HOME=/opt/autonomous/home","PLAYWRIGHT_VERSION=1.49.1","/bin/sh","-ec","<web.sh bytes>"]
```

- The `ENV` line is present only when the recipe has variables. Android adds
  `ENV PATH="${PATH}:/opt/android/cmdline-tools/latest/bin:/opt/android/platform-tools:/opt/android/emulator"`.
- The script text is passed inline (exec form). The build context stays: Dockerfile,
  `steps.json`, the declared manager files. No recipe file is copied into the image.
- Step labels: `capability: web (playwright <v>)`, `capability: desktop`,
  `capability: android`, `capability: docker`. They print as `step     <label>` lines and a
  failure names them (`image build failed at step: capability: web (playwright 9.9.9)`).
- Labels: plus `dev.autonomous.target.capabilities=<digest>`.

## `ensure` — start line

`image    <tag> building (changed: <categories>)` now lists `capabilities` among the
categories, in the order `base, capabilities, packages, manager files, setup`. A previous
image without the capabilities label compares as no capabilities.

## `ensure` — declared environment

The written JSON gains `capabilities` (see [declared-environment.md](declared-environment.md)).
The write rules are unchanged.

## `engine` (new subcommand)

```text
target_image.py engine --root <abs orchestrator root> --segment S --state-root T --uid U --gid G
```

| Step | Behavior |
|---|---|
| 1 | Take `T/target-images/S/build.lock` (same lock and wait line as `ensure`). |
| 2 | `docker image inspect autonomous-engine:local` succeeds → `image    autonomous-engine:local reused`, exit 0. |
| 3 | Run `docker build --progress=plain --target engine --build-arg UID=U --build-arg GID=G -t autonomous-engine:local -f <root>/Dockerfile <root>`, logging to `T/target-images/S/build.log`. Print `image    autonomous-engine:local building`. |
| 4a | Exit 0: `image    autonomous-engine:local built`. |
| 4b | Non-zero: the failure block with step `engine image`, then exit 84. Nothing is removed. |

Stdout is always empty. The base and target images are never touched. Exit 2 is returned
for usage problems or Python < 3.11.
