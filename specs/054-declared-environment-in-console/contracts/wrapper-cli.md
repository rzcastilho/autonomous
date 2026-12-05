# Contract: wrapper delta (feature 054)

Only `shell`, `console` and `release` change, and only inside `target_image_ensure`
(053). No new option, no new exit code, no new output line.

## `target_image_ensure <base ref>`

1. Calls `target_image.py ensure … --declared-out "$state_root/target-images/$segment/declared.json"`.
   Exit 84 and every other non-zero exit propagate exactly as in 053; nothing is exported.
2. On success: `AUTONOMOUS_DECLARED_ENV="$(cat <that file>)"; export AUTONOMOUS_DECLARED_ENV`
   (fails with exit 1, `could not read the declared environment for <target>`, if the
   file is missing — a producer bug, never an operator error).
3. Adds `compose.target-image.yaml` as today.

## `compose.target-image.yaml`

Each of `dev`, `console`, `release` gains one entry in its existing `environment` map:

```yaml
    environment:
      AUTONOMOUS_IMAGE: "${AUTONOMOUS_TARGET_IMAGE}"
      AUTONOMOUS_DECLARED_ENV:
```

The null value means "take it from the Compose process environment"; the value is
never interpolated, so `$` inside manager `env` values reaches the container intact.

## Unchanged

- `build|stop|port|viewer|remote|rpc|reset-cache|volumes|test` never call
  `target_image_ensure` and never export the variable (FR-019).
- Start order, refusal codes (2, 79, 3, 80, 83, 84, 75) and every printed line.
- No file is written into the target.

## Tests (`container_target_image_cli_test`, `StubDocker`)

- `StubDocker`'s compose `env` log line records `DECLARED=[${AUTONOMOUS_DECLARED_ENV:-}]`.
- A `console`/`release`/`shell` start records the JSON whose `tag` equals the printed tag.
- `stop`, `rpc` and `volumes` record an empty value.
- A failed build (84) runs no compose call and leaves no `declared.json`.
