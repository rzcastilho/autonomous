# Contract: `scripts/autonomous` start path with registries

Extends specs/055 `contracts/wrapper-cli.md` and 058/059. Only `shell`, `console` and `release`
change. `build|stop|port|viewer|remote|rpc|test` and the `volumes`/`reset-cache` table reads never read
`[[registry]]` or any registry variable.

## Start order

```text
1  options / grammar                      (2, 79)
2  compose version                        (3)
3  resolve_target                         (4)
4  root identity for --published          (80)
5  target_file_check                      (83 / 2)
     check --print-capabilities; run-defaults;
     registries --repo                    (85)   ← NEW, last call of the step
5a capabilities_apply                     (2, 3)
6  published_preflight | require_image    (81/82/80 | 5)
7  identity lookup, host_volumes_refusal, live_check (75)
8  target_image_ensure                    (84)   token-aware build, see target-image-registry.md
8a registries_apply                               ← NEW
9  engine_preconditions …                 (unchanged)
10 volumes_prepare / choose_port / summary / volumes_apply
11 engine_overlay + engine_up
12 run / up
```

## Step 5 addition

`tf_registries="$(python3 "$root/scripts/target_file.py" registries --repo "$target")" || exit $?`.
Exit 85 happens before any pull, identity container, image, container, network or volume (FR-006,
SC-002). No registry ⇒ empty output and nothing else changes.

## Step 8a `registries_apply`

Only when `tf_registries` is non-empty:

1. `python3 target_file.py registries --repo "$target" --write-overlay "$state_root/registries/$segment/applied.compose.json"` (re-validates; a change between steps 5 and 8a refuses with 2/85 like at step 5).
2. `compose_files="$compose_files -f <that path>"`.
3. One summary line: `say "registries $(names joined by ', ')"` — names only.

No registry ⇒ no call, no overlay, no line: every docker/compose argv byte-identical to 059
(asserted with `StubDocker`).

## Environment

The wrapper process keeps the host's `AUTONOMOUS_REGISTRY_TOKEN_*` values in its own env (it never
exports, prints or writes them). `target_image.py` (step 8) and `docker compose` (step 12) inherit them.
Compose passes only the overlay's names, only to `dev`, `console`, `release`.

The overlay holds names only and is rewritten on every start that declares a registry; `stop`
does not read or remove it (no `stop` change).

## Exit codes

| Code | Meaning |
|---|---|
| 85 | NEW: a declared registry's token variable is unset, empty or shorter than 8 characters |
| 84 | build failed, now also: a token was found in a layer (`registry token check`) |
