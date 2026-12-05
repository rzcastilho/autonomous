# Contract: `scripts/autonomous` start path with capabilities

Extends `specs/053-target-image-build/contracts/wrapper-cli.md` and
`specs/046-docker-sidecar/contracts/`. Only `shell`, `console` and `release` change.
`build|stop|port|viewer|remote|rpc|reset-cache|volumes|test` do not read the file and
behave byte for byte as before (FR-026).

## Start order (new step 5a)

```text
1  options / grammar                     (2, 79 — `--android` with --published stays 79)
2  compose version                       (3; --docker flag → ≥ 2.24.4, as today)
3  resolve_target                        (4)
4  root identity for --published         (80)
5  target_file_check --print-capabilities  (83 / 2)
5a capabilities_apply                    (2 viewer, 3 compose for file docker)
6  published_preflight | require_image   (81/82/80 | 5)
7  identity lookup, live_check           (75)
8  target_image_ensure                   (84)
9  engine_preconditions                  (5 | 84 engine image build)
10 volumes_prepare / choose_port / summary / volumes_apply
11 engine_overlay + engine_up            (76 / 77 / 78)
12 run / up, wait_for_console
```

## `capabilities_apply`

| Condition | Effect |
|---|---|
| `--viewer` and `cap_desktop != 1` | `die 2 "--viewer needs image.capabilities.desktop = true in .autonomous.toml"`, preceded by nothing else. The last stderr line is `autonomous: nothing was started; fix .autonomous.toml and retry`. No container, network, volume, pull or build exists (SC-003). |
| `cap_docker = 1` | `with_docker=1`, `engine_from_file=1`. If `--docker` was not given: Compose ≥ 2.24.4 or `die 3 "image.capabilities.docker needs Docker Compose >= 2.24.4 (found: …)"`. |
| `cap_android = 1` and no `--android` | The same `/dev/kvm` block as the flag: usable → `AUTONOMOUS_KVM_GID` + `compose.android.yaml`; else the same warning line, no overlay, continue. Allowed with `--published`. |
| `--viewer` (after the check) | `compose.desktop-viewer.yaml` when `with_docker != 1`. With docker, `engine_overlay` adds `compose.engine-viewer.yaml` (unchanged). For these three commands this decision moves here from top level. |
| no capability on, no flag | No output, no compose file added, so the argv sequence is byte-identical to 054 (asserted with `StubDocker`). |

## `engine_preconditions` (changed)

```text
missing autonomous-engine:local
  ├─ engine_from_file=1 and not --published → python3 target_image.py engine … (84 on failure)
  └─ otherwise                               → die 5 (unchanged message)
agent image without docker client          → die 5 (unchanged; the target image gets it from the docker recipe)
```

A published start keeps pulling `<registry>/autonomous-engine:<ref>` in
`published_preflight`, because `with_docker=1` is set before it runs.

## Unchanged by design

- Exactly one sidecar: flag plus file set the same `with_docker`. There is no second
  overlay (FR-016).
- Refusals 76/77/78, `engine_remove` traps, `wait_for_console` teardown, the
  `AUTONOMOUS_CONTAINER_ENGINE_REQUESTED` advertisement and `stop`'s engine detection.
- The build flags `--web|--desktop|--android|--docker` on `build` (FR-024).

## Volumes

`volumes_context` adds `"capability_vars": {VAR: name}` for the recipes in use, `{}` when
none. `volumes.py plan` refuses a volume `env` entry that names one:
`volume[<n>].env.<VAR>: <VAR> is set by image.capabilities.<name>` (exit 2, existing block).
