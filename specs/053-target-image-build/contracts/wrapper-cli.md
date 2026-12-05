# Contract: wrapper start sequence and exit codes (053)

Extends [052 wrapper-cli.md](../../052-target-file-start-refusal/contracts/wrapper-cli.md).

## Start sequence

`shell`:

1. options/grammar (2, 79) → compose (3) → `resolve_target` (4)
2. `target_file_check` (83, 2)
3. `require_image "$DEV_IMAGE"` (5)
4. identity lookup (segment)
5. **`target_image_ensure "$DEV_IMAGE"`** (84); sets and exports `AUTONOMOUS_TARGET_IMAGE`, adds `-f compose.target-image.yaml`
6. `engine_preconditions` (target tag), `volumes_prepare` (target tag), port, summary, `volumes_apply`, run

`console | release [--published <ref>]`:

1. options/grammar (2, 79) → compose (3) → `resolve_target` (4)
2. published root identity (80)
3. `target_file_check` (83, 2)
4. `published_preflight` (81, 82, 80, 1) or `require_image` (5)
5. identity lookup (segment)
6. **live check, moved up**: running container of `autonomous-<segment>` → 75
7. **`target_image_ensure "$image"`** (84), as above
8. **live check again** (75): a concurrent start of the same target may have come up while
   this one waited for the build lock. Without this second check, `up -d` would recreate its
   container
9. `engine_preconditions`, `volumes_prepare`, port, summary, `volumes_apply`, engine, up

Nothing before step 7 (console/release) or step 5 (shell) creates a container,
network or volume, except the existing ephemeral `--rm` identity container.

Commands that never call `target_image_ensure` (FR-026): `build`, `stop`, `port`,
`viewer`, `remote`, `rpc`, `reset-cache`, `volumes`, `test`.

## `target_image_ensure <base ref>`

```sh
python3 "$root/scripts/target_image.py" ensure \
  --repo "$target" --segment "$segment" --base "$1" --state-root "$state_root"
```

- stdout: exactly one line, the tag (on exit 0 only).
- stderr: every human line (see [target-image.md](target-image.md)).
- exit 0: tag ready. Exit 84: build failed. Exit 1: the docker engine could not be
  queried (base inspect failed). Any other non-zero exit is propagated.

## `stop --purge`

After `down -v` and the existing volume removal:

```sh
docker image ls --format '{{.Repository}}:{{.Tag}}' \
  --filter label=dev.autonomous.kind=target-image \
  --filter label=dev.autonomous.segment=<segment>
```

Each listed image is removed with `docker image rm <ref>`, and the wrapper prints `<ref> removed`.
A failure dies 1, like the volume removals. Plain `stop` removes no image.

## Exit codes (header comment of `scripts/autonomous`)

Adds: **84** the target image build failed (feature 053).

## `compose.target-image.yaml`

```yaml
services:
  dev:     { image: "${AUTONOMOUS_TARGET_IMAGE}", pull_policy: never, environment: { AUTONOMOUS_IMAGE: "${AUTONOMOUS_TARGET_IMAGE}" } }
  console: { image: "${AUTONOMOUS_TARGET_IMAGE}", pull_policy: never, environment: { AUTONOMOUS_IMAGE: "${AUTONOMOUS_TARGET_IMAGE}" } }
  release: { image: "${AUTONOMOUS_TARGET_IMAGE}", pull_policy: never, environment: { AUTONOMOUS_IMAGE: "${AUTONOMOUS_TARGET_IMAGE}" } }
```

It is added after `compose.published.yaml`, and no overlay added later sets `image:`. The
volumes overlay sets environment only. Engine overlays are unaffected: the sidecar keeps its
own image.
