# Research: Target image build

All Technical Context unknowns are resolved below. Facts marked **verified** were
checked against the local images (`autonomous-release:local`, `autonomous-dev:local`)
or the source on 2026-11-21.

## R1. Where the build logic lives

- **Decision**: New stdlib script `scripts/target_image.py` with one subcommand,
  `ensure`. It does the whole job: it hashes the inputs, takes the lock, checks
  for the tag, generates the build context, runs `docker build`, prints the step
  lines, labels the image and removes old images. `scripts/autonomous` calls it once
  per start and reads the tag from stdout.
- **Rationale**: This follows `volumes.py` and `target_file.py`. The work needs TOML
  parsing, a canonical hash, a file lock, parsing of a subprocess stream, and
  bounded output. None of that is reasonable in POSIX `sh`. Python 3.11 is
  already required once a target file exists (feature 052). Because
  the script runs `docker build` itself, it knows the exit status without
  `pipefail`, which POSIX `sh` lacks.
- **Alternatives**: Shell functions in the wrapper. Rejected: no `pipefail`, a
  fragile hash, and no portable lock with automatic release. A compose `build:`
  service for the target layer. Rejected: compose would need the
  Dockerfile on disk under the orchestrator tree, and it gives no control over
  step output or failure classification.

## R2. Hash inputs and normalization

- **Decision**: `hash = sha256(canonical JSON of {"generator": G, "base": <base image ID>,
  "image": <normalized [image]>, "files": [[<manager>, <rel path>, sha256(bytes)], ...]})`.
  The tag uses the first 16 hex characters. "Normalized" means the parsed `image`
  table (absent: `{}`), serialized with `json.dumps(sort_keys=True,
  separators=(",", ":"), ensure_ascii=False)`. Table keys are sorted, and arrays
  keep their order. Manager order and command order change the layers, so
  they change the hash. `G` is a constant in `target_image.py` that is raised
  whenever the generated Dockerfile shape changes.
- **Rationale**: Parsing drops comments and whitespace. Sorting the keys drops key
  order (FR-003, SC-004). Only `image`, the base and the files feed the hash, so
  `[run]`, `[[volume]]` and `[[registry]]` cannot change it (FR-004).
  Manager files are hashed byte for byte, as the spec edge case requires. `G`
  is how a new recipe, decided by the orchestrator and not by the file, causes a
  rebuild. It is the analogue of the "capability recipe content" term in the source
  document.
- **Alternatives**: Hash the raw TOML text. Rejected: whitespace and comments would
  rebuild the image (SC-004). Use Docker's layer cache as the identity. Rejected:
  there would be no stable tag, and nothing to print or clean up.

## R3. Base identity

- **Decision**: The base is `$DEV_IMAGE` (`shell`, `console`), `$RELEASE_IMAGE`
  (`release`) or the pulled published reference (`release --published`). This is
  the image the start already resolves. Its identity is `docker image inspect -f
  '{{.Id}}' <base>`. The Dockerfile names the base by reference (`FROM <ref>`).
- **Rationale**: The image ID is a content digest that works for local and pulled
  images alike. Local images have no `RepoDigests` (**verified**:
  `autonomous-release:local` only has a synthetic one). Rebuilding the local image,
  or pulling a new published image under the same tag, changes the ID, and so the
  tag (US2-4). `FROM <ref>` avoids depending on BuildKit's handling of bare
  `sha256:` references. The gap between inspect and build is a few milliseconds,
  and the lock (R8) covers concurrent starts.
- **Alternatives**: Use `RepoDigests[0]`. Rejected: it is absent on local builds.

## R4. Build mechanism and isolation

- **Decision**: `docker build --progress=plain -t <tag> -f <ctx>/Dockerfile <ctx>`,
  where `<ctx>` is a fresh temporary directory that holds only `Dockerfile` and
  `files/<rel path>` for each declared manager file. The call passes no
  `--secret`, `--ssh`, `--build-arg`, `--build-context`, `-v` or `--network host`.
  There is no `# syntax=` line, so no frontend image is pulled. The build uses
  the default network, so outbound access is allowed. The process environment
  passed to `docker build` is the wrapper's own. BuildKit does not forward it
  into `RUN` steps.
- **Rationale**: FR-008, FR-009 and US5. A Docker build cannot bind-mount host
  paths without `--mount=type=bind` from a named context, and the generator never
  emits one. The build context is the only target data sent, so SC-009 holds by
  construction. Outbound network access settles the open checklist item:
  installers such as `curl https://mise.run | sh` need it, and there is no
  credential to leak.
- **Alternatives**: `docker run` + `docker commit`. Rejected: it gives no layer
  cache, and the mounts would be easier to get wrong. `--network none`. Rejected: it
  breaks every installer.

## R5. Generated layers, root, and permissions

- **Decision**: The Dockerfile is generated in the order of FR-007:
  `USER root` → one `RUN` for `apt` (update, install `--no-install-recommends`,
  clean lists) → for each manager: one `RUN` per `install` command, `COPY` of its
  files to `/opt/autonomous/target/<rel>`, `WORKDIR /opt/autonomous/target`, one
  `RUN` per `run` command, `ENV` for `env`, and the manager `path` → one `RUN` per
  `setup` command → the closing steps (R6, R7) → restore the base's `USER` and
  `WORKDIR` (read from `docker image inspect`). Every declared command runs in
  exec form, `["/usr/bin/env", "HOME=/opt/autonomous/home", "/bin/sh", "-ec", <cmd>]`.
  The string goes through `json.dumps`, so quoting never breaks.
- **Rationale**: Root inside the build is the clarified answer. `/root` is mode
  `0700` (**verified**), so a tool installed under root's `HOME` would be
  unreachable for the image user. A world-readable build `HOME` avoids that trap
  without setting `HOME` in the image environment. An image `ENV HOME` would
  override the session user's home (feature 050). One `RUN` per command gives each
  command its own cache layer and its own failure name (FR-021).
- **Alternatives**: Run commands as the image user. Rejected by the clarification,
  and `apt` needs root. Set `ENV HOME`. Rejected for the reason above.

## R6. Tools usable by any non-root user (FR-010, US4)

- **Decision**: Two closing steps. (1) `permissions`: `chmod -R a+rX
  /opt/autonomous`. (2) `permissions check`: as UID/GID `65534` (via `setpriv
  --reuid=65534 --regid=65534 --clear-groups`), for each manager `path` entry, the
  directory must be searchable. Every entry that root can execute must also be
  executable by 65534 (`test -x`, which follows symlinks). The first miss fails the
  build, and the step is named `permissions: <path entry>: <file>`.
- **Rationale**: The orchestrator does not know managers by name, so it cannot
  know where each one writes. It can fix its own tree and *prove* that the declared
  `path` works for an arbitrary non-root UID, failing at build instead of in a
  session. `setpriv` is in util-linux, which is essential in Debian (**verified**:
  `/usr/bin/setpriv` in the release image). UID 65534 has no account entry,
  as an arbitrary host UID under feature 050 does not.
- **Alternatives**: Run `chmod -R a+rX` on every `path` and its symlink targets.
  Rejected: shims point into trees outside the declared `path`, so a recursive
  chmod could not reach them all. Run the check at session start. Rejected: the
  failure would surface too late.

## R7. Agent CLI keeps working (FR-012)

- **Decision**: The target image sets `ENV CLAUDE_CLI_PATH=/usr/local/bin/claude`.
  A closing step, `agent CLI check`, runs that binary with `--version` as UID 65534.
  If the binary does not run, the build fails under that step name.
- **Rationale**: The base CLI is a native ELF binary
  (`/usr/local/bin/claude` → `.../claude-code/bin/claude.exe`, **verified**), so a
  second `node` on `PATH` cannot break it. The remaining risk is a manager `path`
  that holds its own `claude` or `claude-code`. The SDK searches `PATH` for
  those names (`cli_subprocess_core` `ProviderCLI`, `path_candidates`), and
  `CLAUDE_CLI_PATH` is its documented override, consulted first. `--version`
  as 65534 works (**verified**). The check catches a manager that overwrote
  `/usr/local/bin/claude`.
- **Alternatives**: Pin the internal `claude.exe` path. Rejected: it is internal to
  the package and changes across CLI versions.

## R8. Per-segment build lock (FR-025)

- **Decision**: `fcntl.flock` on `$state_root/target-images/<segment>/build.lock`.
  The script tries a non-blocking lock first. When that fails, it prints
  `autonomous: waiting for another start of this target to build its image` and then
  blocks. The lock covers the tag check, the build and the cleanup. It is released
  when the process exits, normally, on error, or on a signal.
- **Rationale**: The kernel releases a `flock` with the file descriptor, so an
  interrupted build can never leave the lock held. Different segments use different
  files (FR-024). The exit-75 check is untouched (FR-025).
- **Alternatives**: A lock directory (`mkdir`). Rejected: a stale lock survives a
  crash. Host `flock(1)`. Rejected: Python already holds the build, so the lock
  belongs in the same process.

## R9. Step lines, log, failure tail

- **Decision**: `ensure` streams the build output to
  `$state_root/target-images/<segment>/build.log`, replacing it each time. The
  terminal shows only step lines. The script recognises a step start from
  BuildKit plain lines `#<v> [<k>/<n>] ...` (legacy builder: `Step <k>/<n> :`),
  maps `<k>` to the step table it generated, and prints the label once per step.
  On failure, it takes the failing step from the `#<v> ERROR` vertex (the last
  started, unfinished step when unmappable, else `build`), then prints the step,
  the last 40 log lines, and the log path, and exits 84.
- **Rationale**: FR-014a/b and FR-021. Step numbering is stable in both builders.
  The fallback makes sure a format change degrades the message without hiding the
  failure.
- **Alternatives**: Echo a marker from inside each `RUN`. Rejected: a cached step
  prints nothing, and the marker pollutes the log.

## R10. "What changed" and cleanup

- **Decision**: Each target image carries these labels: `dev.autonomous.kind=target-image`,
  `dev.autonomous.segment=<segment>`, and one digest per category,
  `dev.autonomous.target.{base,packages,managers,setup}`. After a build, the
  script compares those labels with the segment's most recently created other target
  image. With no previous image, it prints `first image of this segment`. When
  the hashes differ but no category does (a new generator `G`), it prints
  `changed: image recipe`. Cleanup lists `label=kind` + `label=segment` images
  other than the new tag. It skips any image that a container uses
  (`docker ps -a -q --filter ancestor=<id>`) and removes the rest with
  `docker image rm` (no `-f`). A removal failure is a warning and never changes
  the exit code. `stop --purge` removes every image with the two labels after `down`.
- **Rationale**: FR-015 to FR-018. Filtering on labels scopes cleanup to one
  segment by construction, so neither the base nor another segment's images can
  match. `ps -a` also counts stopped containers, which pin an image, so cleanup
  never forces.
- **Alternatives**: Filter by repository name. Rejected: names are derived, and a
  label is exact.

## R11. Session `PATH` (FR-011, amended)

- **Decision**: New pure module `Autonomous.SessionPath`.
  `prefixed(env)` takes `%{"AUTONOMOUS_VOLUME_PATH", "AUTONOMOUS_TARGET_PATH",
  "PATH"}` and returns `nil` when both prefixes are empty. Otherwise it returns
  the volume dirs, then the target dirs, then the inherited `PATH`, colon-joined,
  with the first occurrence of each directory kept.
  `PhaseRequest.session_metadata/1` adds `"PATH"` to the launch env only when the
  result is not `nil`. The entrypoint never prepends the target prefix. Its new first
  step, `target_path_strip`, removes the `AUTONOMOUS_TARGET_PATH` dirs from `PATH`
  (the image `ENV PATH` put them first), so entrypoint helpers (`python3`, `node`,
  `git`, `gh`, `mise`) and the VM run on the base toolchain. `vm_exec` keeps its
  feature-041 behaviour. `docker exec` shells keep the image `PATH`.
- **Rationale**: The VM prepends `/app/erts-*/bin:/app/bin` to its `PATH`
  (**verified**: `/app/erts-16.4.0.6/bin:/app/bin:/usr/local/sbin:...`), and sessions
  inherit it. In the dev shape, `mise exec` puts the orchestrator's Erlang first,
  and the `elixir` launcher resolves `erl` through `PATH`. Its `ERTS_BIN` cannot be
  overridden (**verified**). So the only point that runs after the VM boots and
  before each session is the launch env. Volume dirs keep their feature-041 place
  ahead of everything. Feature 041 had the same latent bug, and this fixes it.
  With nothing declared, the launch env is byte-identical to today's, and
  `session_env_inheritance_test`'s no-`PATH` assertion still holds for that case.
- **Alternatives**: Prepend in the entrypoint. Rejected: in the dev shape the VM
  could boot on a target-installed `erl`, and in the release shape erlexec
  re-prepends its own dirs anyway.

## R12. Start-sequence placement

- **Decision**: `shell`: … identity → `target_image_ensure "$DEV_IMAGE"` →
  `engine_preconditions`, `volumes_prepare` and the compose run use the target tag.
  `console|release`: … identity → exit-75 live check (moved up) →
  `target_image_ensure "$image"` → the same live check again → `engine_preconditions` →
  `volumes_prepare` → port → up. The check runs twice because a second start of the
  same target can pass the first check, wait on the build lock, and meanwhile the
  first start brings its instance up. That second start's `up -d` would then
  recreate the first start's container. A new overlay, `compose.target-image.yaml`, sets `image:` and
  `AUTONOMOUS_IMAGE` for `dev`, `console` and `release` to
  `${AUTONOMOUS_TARGET_IMAGE}`. It is added right after
  `compose.published.yaml`, so it overrides that file's `image:`. No overlay added later
  (volumes, engine) sets `image:`.
- **Rationale**: The identity lookup must come first, because the segment names the
  tag. That lookup is an ephemeral `--rm` container in the bootstrap project and
  leaves nothing behind. Moving the 75 check ahead of the build avoids a long build
  for a target that is already served. That check is a read-only `docker ps`. Volume
  planning reads the image environment for `PATH` composition, so it must see the
  target image. This follows the `compose.published.yaml` pattern (feature 049).
- **Alternatives**: Run the build before the identity lookup. Rejected: there is no
  segment yet. Interpolate `image:` in `compose.yaml`. Rejected: `build` tags the
  same services and would then need the variable unset.

## Risks carried into tasks

- **Dev shape shares `/opt/mise`.** The dev base sets `MISE_DATA_DIR=/opt/mise`, and the
  variable is reserved (feature 041). A target `mise` manager therefore installs into the
  orchestrator's own data dir as root. Its `mise` install command may also
  overwrite `/usr/local/bin/mise`. The release shape, the supported operating shape,
  has neither. Document this in `docs/container.md`. Do not engineer around it.
- **`mise` trust.** A target's `mise.toml` is untrusted in a worktree unless the target
  trusts it. That is the target's job, through its own `run` or `setup`. The
  quickstart fixture shows a system-level trust step. The orchestrator names no
  manager.
- **Shared state root.** `build.lock` and `build.log` live under the state root, which is
  mounted into the container. The log holds no credential (R4). A session could
  hold the lock only while its container runs, and during that time a start is
  refused with 75 anyway.
