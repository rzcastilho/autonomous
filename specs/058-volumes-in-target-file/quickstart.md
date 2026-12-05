# Quickstart: Volumes in the target file

Validation guide. Formats and messages: `contracts/`. Entities: `data-model.md`.

## Prerequisites

- `mise exec -- mix compile` clean (`warnings_as_errors`).
- Local images: `scripts/autonomous build` and `scripts/autonomous build --release`.
- A scratch target repo `$T` with a committed `.autonomous.toml` (`version = 1`).
- A throwaway `XDG_CONFIG_HOME` for the host-file scenarios:
  `export XDG_CONFIG_HOME="$(mktemp -d)"`.

## Hermetic suite (default `mix test`)

```bash
mise exec -- mix test test/autonomous/target_file_py_test.exs \
  test/autonomous/volumes_py_test.exs \
  test/autonomous/container_volumes_cli_test.exs \
  test/autonomous/container_target_file_cli_test.exs \
  test/autonomous/container_target_image_cli_test.exs \
  test/autonomous/web/config_live_volumes_test.exs
mise exec -- mix test
```

Expected: all pass. They cover every rule row of `contracts/target-file-volumes.md`, the step-6a
refusal and its position (no `docker volume`/`build`/`up` in the `StubDocker` log), `volumes --init`
exit 2, `volumes`/`reset-cache` ignoring other tables and the host file, the unchanged target image
tag on a volume-only edit, and the overlay path under the state root.

## Scenarios (by hand)

1. **US1 — declared in the file.** Add a `go-cache` entry (contract example) to `$T/.autonomous.toml`,
   commit, `scripts/autonomous console --target $T`. Expect a `volume go-cache -> …` line,
   `docker volume inspect autonomous-<segment>_vol-go-cache` showing the three labels, and
   `scripts/autonomous volumes --target $T` listing `go-cache … present`. In the container,
   `printenv GOCACHE` is set in `console`; `docker inspect` of the engine sidecar (with `--docker`)
   shows no such mount.
2. **US2 — cache survives the move.** With 041 code, populate `go-cache` from a host
   `volumes.toml`. Switch to 058, move the entry into the file, delete the host file, start. Expect
   the same volume ID (`docker volume inspect -f '{{.CreatedAt}}'` unchanged) and its content.
3. **US3 — host file refused.** `mkdir -p $XDG_CONFIG_HOME/autonomous/targets/<segment>` and touch
   `volumes.toml` there; start. Expect exit 2, the three-line block of `contracts/wrapper-cli.md`,
   and no new container, network or volume (`docker ps -a`, `docker network ls`,
   `docker volume ls` diff empty; with `--published` the pulled base image is the only change —
   research R4). `volumes --target $T` and `reset-cache --target $T` print nothing about it.
   `scripts/autonomous volumes --target $T --init` exits 2 naming the command.
4. **US4 — overlap.** Manager `path = ["/opt/toolchain/mise/shims"]` and volume
   `path = "/opt/toolchain"`: start exits 2 with
   `volume[1].path: /opt/toolchain would hide image.manager[1].path[1] (/opt/toolchain/mise/shims)`.
   Same variable in a manager `env` and a volume `env`: `volume[1].env.<VAR>: <VAR> is already set by
   image.manager[1]`. Both appear in one block with any other violation (SC-004).
5. **US5 — no rebuild.** Start once, edit only `[[volume]]`, start again: the start line reports the
   image reused under the same `autonomous-target-<segment>:<hash16>` tag.
6. **Configuration page.** Open `/config`: the declared-volumes group shows `<target>/.autonomous.toml`
   as the declaration and each volume with its space used.

## Smoke

`scripts/container-smoke.sh volumes` (updated to write `[[volume]]` into the fixture target file and to
check the host-file refusal).
