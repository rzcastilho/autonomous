# Contract: target image build with registries

Extends specs/053 `contracts/target-image.md` and 055 `target-image-capabilities.md`. With no
`[[registry]]` the Dockerfile, steps table, argv, log, labels and tag are byte-identical to 059.

## Plan

`Plan.registries = [(name, variable)]` from the file, file order. Not in `Plan.inputs`; `G` unchanged;
tag and labels unchanged by any registry edit (FR-009).

## Dockerfile (≥ 1 registry)

Manager `install` and `run` commands and `setup` commands only:

```dockerfile
RUN --mount=type=secret,id=internal-npm,required=true \
    ["/usr/bin/env","HOME=/opt/autonomous/home","/bin/sh","-ec","<prelude>\n<command>"]
```

- one `--mount=type=secret,id=<name>,required=true` per registry, file order;
- `<prelude>` = per registry `AUTONOMOUS_REGISTRY_TOKEN_<NAME>="$(cat /run/secrets/<name>)"; export AUTONOMOUS_REGISTRY_TOKEN_<NAME>`;
- step labels, step table ordinals and the printed `step …` lines are unchanged (the prelude is not in
  the label);
- capability recipes, `packages:`, `COPY`, `permissions`, `permissions check` and `agent CLI check`
  get no mount and no prelude.

## Argv (≥ 1 registry)

```text
docker build --progress=plain \
  --secret id=<name>,env=AUTONOMOUS_REGISTRY_TOKEN_<NAME>   (per registry, file order)
  -t <tag> -f <ctx>/Dockerfile <ctx>
```

`--secret` is the only addition and only in this form; still no `--ssh`, `--build-arg`,
`--build-context`, `--network`, `--mount`, `-v`. Values come from the inherited env, never argv.

## Output masking

Before each line is written to `build.log` and fed to the tracker, every token value (read from the
env for declared registries, longest first) is replaced by `[masked:AUTONOMOUS_REGISTRY_TOKEN_<NAME>]`.
The failure tail and permission-miss parsing read the masked log only.

## Post-build layer check (`registry token check`)

After a successful build with ≥ 1 registry (never on reuse):

1. `docker save <tag>` streamed into `tarfile`; every regular member of every layer tar is scanned for
   each token value's bytes (chunked, overlap = longest token − 1).
2. Hit → `docker image rm <tag>`; failure block:
   ```text
   autonomous: image build failed at step: registry token check
   autonomous: AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM was written to the image: opt/autonomous/home/.npmrc
   autonomous: reference the variable instead of writing its value (see docs/runbook.md)
   autonomous: full build log: <log>
   autonomous: nothing was started; fix .autonomous.toml and retry
   ```
   exit **84**. The value never appears. Older images are not touched; `declared.json` is removed.
3. No hit → normal success path (cleanup of older images, declared JSON, tag on stdout).

## Declared environment

`declared_environment(plan)` adds `"registries": [{"name","ecosystem","url"}]` only when ≥ 1 registry
(see declared-environment.md).

## Guarantees (hermetic tests, `target_image_py_test`)

- no registry: Dockerfile/argv/declared JSON byte-identical to a 059 fixture;
- with registries: `--secret` per registry in the exact form; mounts only on manager/setup RUNs;
- tag identical with and without a registry table;
- a fake build that echoes the token: log and stderr contain only the masked form;
- a fake `docker save` stream containing the token: exit 84, `image rm` called, value absent from output.
