# Contract: Generated Dockerfile order (amends 053 `contracts/target-image.md`)

Only the per-manager block changes. Everything else in the 053 contract (prepare, labels,
capabilities 055, packages, setup, closing steps, stderr lines, exits, isolation, registry secrets 060)
stays as written.

## Per manager, file order (normative from 073)

```dockerfile
# per manager, file order
ENV <K>="<V>" …                                                                    # manager env (when non-empty)
ENV PATH="<manager path…>:${PATH}"                                                 # when path non-empty
RUN ["/usr/bin/env","HOME=/opt/autonomous/home","/bin/sh","-ec","<install cmd>"]   # each
COPY files/<rel> /opt/autonomous/target/<rel>                                       # each
WORKDIR /opt/autonomous/target
RUN ["/usr/bin/env","HOME=/opt/autonomous/home","/bin/sh","-ec","<run cmd>"]       # each
```

Replaced (053, pre-073): `install`, `COPY`, `WORKDIR`, `run`, then `ENV <env>`, then `ENV PATH`.

## Rules

- `ENV <env>` precedes `ENV PATH` (same relative order as before).
- Both lines are uncounted, unprinted instructions: no `autonomous: step` line, no step-table label,
  BuildKit ordinals unchanged.
- With registries (060), manager `RUN` steps keep the secret mounts and token prelude unchanged.
- Generator version `G = 2`. An image built with `G = 1` is never reused; the start prints
  `building (changed: image recipe)` once.
- The final image environment (every variable, `PATH`, `AUTONOMOUS_TARGET_PATH`) equals what `G = 1`
  produced for the same file.

## Edit to apply to `specs/053-target-image-build/contracts/target-image.md`

Move the two `ENV` lines of the per-manager block above the `install` `RUN`, and add under the block:

> Amended by feature 073: a manager's `env` and `path` take effect before its own `install` and `run`
> (generator version 2). See `specs/073-manager-env-before-steps/contracts/target-image-order.md`.
