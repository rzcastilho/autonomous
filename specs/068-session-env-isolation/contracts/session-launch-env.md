# Contract: session launch environment (068)

This contract defines what every orchestrator session's agent process receives. It applies
to all six session kinds (phase, implement chunk, remediation, auto-remediation, PR describe,
init) and to every routed harness (066). It extends `specs/053-target-image-build/contracts/session-path.md`
and the 065 overlay note in `docs/harness-contract.md`.

## C1. Orchestrator-only names are absent

For every name `N` with `SessionEnv.orchestrator_only?(N)` (data-model.md):

- if the target does not declare `N`, then `N` is **not** in the agent process
  environment. It is not even present with an empty value (FR-005);
- if the target declares `N = v` (manager `env` or `[[volume]]` `env`), then the agent
  process has `N=v` exactly (FR-003), whatever the VM holds.

Of the list, only `MIX_ENV`, `MIX_ARCHIVES`, `ROOTDIR`, `BINDIR`, `EMU` and `PROGNAME` can
be declared. `RELEASE_*` and `PHX_SERVER` stay reserved by the target file validator, so
they are always absent.

## C2. Everything else is unchanged

Every other variable the container provides is inherited exactly as before 068 (FR-004).
This includes `HOME`, locale, `MIX_HOME`, `HEX_HOME`, `MISE_*`, capability variables,
registry token variables and harness credential variables. The shell limits (032) and the
prefixed `PATH` (053) are still set by the overlay with the same values.

## C3. Transport

`Harness.v3_request/1` still sends `env_mode: :overlay`. A removed name travels as
`{N, false}` in `env`. The `jido_harness` process drivers unset it: erlexec
`{env, [{N, false}]}` on Unix, `Port.open` `{N, false}` on Windows (research R1). No
wrapper, no `env -u`, no `:replace` mode.

## C4. The orchestrator VM is untouched

The VM keeps every orchestrator-only variable. No `System.delete_env/1` or
`System.put_env/2` is added (FR-006). The boot captures of 048, 054 and 059 don't change
(FR-007). Helper commands (git, `gh`, `scripts/target_*.py`) keep their current
environment.

## C5. Target file

`scripts/target_file.py check` accepts `MIX_ENV` in a manager `env` or in a `[[volume]]`
`env`. It still refuses `RELEASE_*`, `PHX_SERVER` and every other reserved name with the
same reason text as before.

## C6. Guard (FR-008)

The default suite fails when any orchestrator-only name in the baseline environment (the
environment a session with an empty overlay receives) reaches the environment of any
session kind and the fixture doesn't declare it. The failure message names the variable and
the session kind, for example:
`MIX_ENV reached the :remediation session (not declared by the fixture)`.
