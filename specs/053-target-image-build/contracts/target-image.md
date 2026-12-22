# Contract: `scripts/target_image.py ensure`

Stdlib only, Python ≥ 3.11. It is called only after `target_file.py check` exited 0.

```text
python3 scripts/target_image.py ensure --repo <abs target> --segment <segment> \
        --base <image ref> --state-root <abs state root>
```

## Sequence

1. Parse `<repo>/.autonomous.toml`. Compute the inputs and the tag ([data-model.md](../data-model.md)).
   Base ID via `docker image inspect -f '{{.Id}}' <base>`. A failure exits 1:
   `autonomous: could not inspect base image <base>`.
2. Take the `flock` on `<state-root>/target-images/<segment>/build.lock` (wait line if busy).
3. If `docker image inspect <tag>` succeeds, print the reuse line, write the tag to stdout, and exit 0.
4. Generate the context in a temporary directory: `Dockerfile`, `files/<rel>`, and the step table.
5. Run `docker build --progress=plain -t <tag> -f <ctx>/Dockerfile <ctx>`, with all output
   sent to `build.log`, and a step line printed at each step start.
6. Failure: print the failure block and exit 84. No image is removed.
7. Success: print the built line, run cleanup, write the tag to stdout, and exit 0.

## Generated Dockerfile (shape, normative order)

```dockerfile
FROM <base ref>
USER root
LABEL dev.autonomous.kind="target-image" dev.autonomous.segment="<segment>" \
      dev.autonomous.target.base="…" dev.autonomous.target.packages="…" \
      dev.autonomous.target.managers="…" dev.autonomous.target.setup="…"
RUN mkdir -p /opt/autonomous/home /opt/autonomous/target                            # prepare (not printed)
# packages (only when image.apt is non-empty)
RUN apt-get update && apt-get install -y --no-install-recommends <pkgs> && rm -rf /var/lib/apt/lists/*
# per manager, file order
ENV <K>="<V>" …                                                                    # manager env (when non-empty)
ENV PATH="<manager path…>:${PATH}"                                                 # when path non-empty
RUN ["/usr/bin/env","HOME=/opt/autonomous/home","/bin/sh","-ec","<install cmd>"]   # each
COPY files/<rel> /opt/autonomous/target/<rel>                                       # each
WORKDIR /opt/autonomous/target
RUN ["/usr/bin/env","HOME=/opt/autonomous/home","/bin/sh","-ec","<run cmd>"]       # each
# setup
RUN ["/usr/bin/env","HOME=/opt/autonomous/home","/bin/sh","-ec","<setup cmd>"]     # each
# closing steps (always)
ENV AUTONOMOUS_TARGET_PATH="<all manager paths, file order>" CLAUDE_CLI_PATH="/usr/local/bin/claude"
RUN mkdir -p /opt/autonomous && chmod -R a+rX /opt/autonomous                       # permissions
RUN <setpriv 65534 check over each manager path entry>                               # permissions check (only with path entries)
RUN setpriv --reuid=65534 --regid=65534 --clear-groups env HOME=/tmp /usr/local/bin/claude --version   # agent CLI check
USER <base Config.User>
WORKDIR <base Config.WorkingDir>
```

> Amended by feature 073: a manager's `env` and `path` take effect before its own `install` and `run`
> (generator version 2). See `specs/073-manager-env-before-steps/contracts/target-image-order.md`.

- `AUTONOMOUS_TARGET_PATH` is empty when no manager declares `path`.
- A file with only `version = 1` yields the prepare, label, `ENV`, permissions and agent CLI
  steps only.

## stderr lines

Reuse (the image exists):

```text
autonomous: image    autonomous-target-<seg>:<hash16> reused
```

Build:

```text
autonomous: image    autonomous-target-<seg>:<hash16> building (changed: packages, manager files)
autonomous: step     packages: libpq-dev pkg-config
autonomous: step     mise: curl -fsSL https://mise.run | sh
autonomous: step     mise: mise install
autonomous: step     setup: corepack enable
autonomous: step     permissions
autonomous: step     agent CLI check
autonomous: image    autonomous-target-<seg>:<hash16> built
autonomous: image    removed autonomous-target-<seg>:<old16>
```

- The `(changed: …)` part is `(first image of this segment)` when there is no previous image.
- Wait: `autonomous: waiting for another start of this target to build its image`.
- Cleanup warning (exit code unchanged): `autonomous: warning: could not remove <ref>; it stays until stop --purge`.

Failure (exit 84):

```text
autonomous: image build failed at step: setup: make bootstrap
autonomous: last 40 lines of build output:
<raw lines>
autonomous: full build log: <state-root>/target-images/<seg>/build.log
autonomous: nothing was started; fix .autonomous.toml and retry
```

If the failing step cannot be mapped, the step reads `build`.

## Guarantees

- No `--secret`, `--ssh`, `--build-arg`, `--build-context`, bind mount or host network.
- The context holds `Dockerfile`, the step table and the declared manager files only.
- Images of another segment, the base image, and images that a container uses (`ps -a --filter ancestor=`)
  are never removed. Removal never uses `-f`.
