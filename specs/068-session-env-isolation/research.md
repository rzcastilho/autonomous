# Research: Session environment isolation (068)

All findings below were checked against the code on 2026-12-16 (`jido_harness`
`f810a4ca`, Elixir 1.20.2-otp-28, OTP 28.5.0.6).

## R1. Can the request overlay remove an inherited variable?

**Decision**: Yes. Send the name with the value `false` in `SessionRequest.env`, keep
`env_mode: :overlay`.

**Evidence**:

- `Jido.Harness.Session.Request` types `env` as `Zoi.map(Zoi.string(), Zoi.any())`, so it
  accepts `false`.
- `Session.Transports.ACP.process_spec/2` merges `acp_agent.env`, the configured env and
  `request.env` (`Map.merge`, request last), then passes `env_mode` through.
- `ProcessSpec.valid_env?/1` accepts `string | false | nil` values.
- `ProcessDriver.Erlexec` (the default driver on Unix, `ProcessDriver.default/1`) maps
  `{k, nil}` to `{k, false}` and passes `{env, entries}` to the vendored erlexec.
  `jido_harness_exec.erl` documents `{Var, false}` as "the `Var` env variable is unset"
  (`parse_env([{K,false}|T])`).
- `ProcessDriver.Port` (Windows) maps `false` to `{name, false}`, which `Port.open/2` also
  treats as unset.
- `Jido.Harness.Redaction.secrets_from_env/1` keeps only binary values, so a `false` value
  does not crash it.

**Effect**: the variable is absent in the agent process. It is not set to an empty string
(FR-005). Everything else is inherited as today (FR-004).

**Alternatives considered**:

- `env_mode: :replace` with an explicit allow list. Rejected: it changes every inherited
  variable (FR-004). It would also need a full list of what targets need (`HOME`, `LANG`,
  locale, `TERM`, toolchain defaults), and Clarification A left the toolchain defaults out
  of scope.
- A wrapper (`env -u NAME … claude-agent-acp`). Rejected: the executable comes from the
  harness's ACP agent description, and wrapping it adds a moving part that the overlay
  already gives us.
- `System.delete_env/1` at boot, like features 048, 054 and 059. Rejected: FR-006 says the
  VM keeps `MIX_ENV`, `RELEASE_*`, `PHX_SERVER` and the others. Also, the agent inherits the
  environment the exec port started with, not later `System.*_env` changes (065
  observation, `session_env_inheritance_test` moduledoc).

## R2. The definitive orchestrator-only list (FR-002)

**Decision**: the list has three parts. Each name is removed from every session unless the
target declares it.

| Name(s) | Set by | Why orchestrator-only |
|---|---|---|
| `MIX_ENV` | entrypoint (`dev:*` = `dev`, `dev:test` = `test`) | Selects the orchestrator's own Mix env. This is the issue #89 defect. |
| `MIX_ARCHIVES` | `mise exec` (the elixir tool sets it to the orchestrator's install) | Points at the orchestrator's Elixir install. Observed in issue #89. |
| `RELEASE_*` (prefix) | `bin/autonomous` (Elixir release script) and `rel/env.sh.eex` | Release boot, node name, cookie, distribution. |
| `ROOTDIR`, `BINDIR`, `EMU`, `PROGNAME` | the `erl` start script, for every VM (dev and release) | Erlang VM start variables of the orchestrator's ERTS. |
| `PHX_SERVER` | `compose.yaml` (`PHX_SERVER: "true"`) | Starts the orchestrator's own endpoint. |

Release script exports (Elixir 1.20.2 `release.init.ex`): `RELEASE_ROOT`, `RELEASE_NAME`,
`RELEASE_VSN`, `RELEASE_COMMAND`, `RELEASE_PROG`, `RELEASE_MODE`, `RELEASE_COOKIE`,
`RELEASE_NODE`, `RELEASE_TMP`, `RELEASE_VM_ARGS`, `RELEASE_REMOTE_VM_ARGS`,
`RELEASE_DISTRIBUTION`, `RELEASE_BOOT_SCRIPT`, `RELEASE_BOOT_SCRIPT_CLEAN`,
`RELEASE_SYS_CONFIG`. `HEART_COMMAND` and `ELIXIR_ERL_OPTIONS` appear only in comments, so
they are not exported.

The prefix rule removes these 15 names and any `RELEASE_*` name in the VM environment. The 15
names are also removed when the VM environment doesn't show them, because removing an
absent variable does nothing.

Measured on the host: `env` compared with the environment of `mise exec -- elixir -e
System.get_env()`. The VM adds `BINDIR`, `EMU`, `PROGNAME` and `ROOTDIR` (from `erl`), and
`MIX_ARCHIVES` and `MIX_HOME` (from mise). `MIX_HOME` is a toolchain default, so it stays
(Clarification A).

**Why `ROOTDIR`/`BINDIR`/`EMU`/`PROGNAME`**: GNU make imports the environment as variables,
so a target Makefile that uses `BINDIR ?= …` gets the orchestrator's ERTS `bin` directory. A
target that runs its own `erl` gets these variables set again by its own start script, so
removing them never costs a target anything.

**Why `PHX_SERVER`**: the Phoenix generator writes
`if System.get_env("PHX_SERVER") do config :app, Endpoint, server: true end` in
`config/runtime.exs`, and that code runs in every env. So `mix test` in a Phoenix target
would start its endpoint. This is the same class of harm as `MIX_ENV`, and the variable is
already reserved in the target file.

**Considered and deferred**: the `AUTONOMOUS_*` names the compose file and the entrypoint
set, for example `AUTONOMOUS_SECRET_KEY_BASE`, `AUTONOMOUS_COOKIE_PATH` and
`AUTONOMOUS_NODE_NAME`. Nothing on the session side reads them: a grep of
`scripts/android-emulator`, `scripts/capabilities/*.sh` and `priv/prompts/*.md` finds none.
But removing the prefix goes beyond the issue #89 scope of Clarification A. Record it as a
follow-up. Toolchain defaults (`MIX_HOME`, `HEX_HOME`, `MISE_*`, `PATH`) are out of scope
(Clarification A).

## R3. Where "declared" comes from (FR-003)

**Decision**: read the declarations, not the VM environment. The overlay **sets** the
declared value when a name on the list is declared, and removes the name otherwise.

**Rationale**: the VM environment no longer holds the declared value for these names. The
entrypoint overwrites `MIX_ENV` in the dev shape. `erl` overwrites
`ROOTDIR`/`BINDIR`/`EMU`/`PROGNAME`. `mise exec` overwrites `MIX_ARCHIVES`. The sources are:

- manager `env`: `DeclaredEnvironment.current/0` (`managers[].env`, from
  `AUTONOMOUS_DECLARED_ENV`, captured at boot, feature 054);
- `[[volume]]` `env`: `AppliedVolumes.current/0` (`AUTONOMOUS_VOLUMES`, feature 041/058).

Capability variables (`Autonomous.Capability`, for example `PLAYWRIGHT_BROWSERS_PATH`) and
registry token variables (`AUTONOMOUS_REGISTRY_TOKEN_<NAME>`) are not on the list, so they
are inherited unchanged. A guard test keeps the list disjoint from every capability variable
and from the registry token prefix.

When no declaration exists (a host run, the `init-session` container, or an unparseable
declaration), the declared set is empty: the list is removed and nothing is set. A
declaration that fails to parse is already shown as `unavailable` on the Configuration page
(054). It is not a new failure path.

## R4. Which list names can a target declare today?

**Finding**: `scripts/volumes.py` `reserved_reason/1` covers both volume `env` and manager
`env` (`target_file.py` calls it for both). It reserves the `RELEASE_` prefix and the name
`MIX_ENV` in `RESERVED_VARIABLES`. `PHX_SERVER` is reserved too. So today a target cannot
declare `MIX_ENV`, and US2 scenario 1 cannot be done.

**Decision**: remove `MIX_ENV` from `RESERVED_VARIABLES`. The `RELEASE_` prefix and
`PHX_SERVER` stay reserved.

- `MIX_ENV` reached the VM only through a declaration, so un-reserving it doesn't change
  the VM (FR-006). In the dev shape the entrypoint overwrites it. The release VM doesn't
  read it, because `config_env()` is fixed at build time.
- A declared `RELEASE_*` would change the orchestrator's release boot. The release script
  defaults several of them through `${RELEASE_TMP:-…}`, so un-reserving the prefix would break
  FR-006. FR-003 is therefore vacuous for `RELEASE_*` and `PHX_SERVER`. Plan and docs say so.
- `MIX_ARCHIVES`, `ROOTDIR`, `BINDIR`, `EMU` and `PROGNAME` are already declarable. A
  declared value reaches the session (R3).

`test/autonomous/volumes_py_test.exs` "reserved variables, every class" drops `MIX_ENV` and
gains a positive case. No Elixir copy of the reserved list exists (grep of `lib/`).

## R5. One build site

`PhaseRequest` is the only module that calls `SessionRequest.new!/1` (grep of `lib/`), from
`build/3`, `build_remediation/3` and `build_init/1`. All three use the private
`session_env/1`. Every session kind goes through it: phase, implement chunk, remediation,
auto-remediation, PR describe and init. Hooking `session_env/1` covers FR-001 at one site.

## R6. How the guard test observes "present at VM start"

The 065 observation says the agent inherits the exec port's start-time environment, so a
test cannot add a variable at run time.

**Decision**: the guard reads a **baseline**. It sends a hand-built `SessionRequest` with
`env: %{}` through `PhaseSession.run/3` and the fake agent, and records `FakeAcp.last_env/0`.
Every list name in the baseline is then expected to be absent from each builder's received
environment. The test asserts that the baseline holds at least `ROOTDIR`, `BINDIR`, `EMU`
and `PROGNAME`, which `erl` always sets, so the guard can't pass vacuously. In the
`dev:test` container the baseline also holds `MIX_ENV`, `MIX_ARCHIVES` and `PHX_SERVER`.
A failure names the variable and the session kind (FR-008).

The declared case passes declarations through a `PhaseRequest` option (`:declared_env`),
the same injection style as the other builder options. The real readers
(`DeclaredEnvironment`, `AppliedVolumes`) keep their own tests.

## R7. Sub-shells and `mise exec` inside a session

A session's `mise exec` sets `MIX_ARCHIVES` for the toolchain **the target** activates.
That value comes from the target's own tool, not from the orchestrator, so the edge case in
the spec ("must not get the variable back from the orchestrator's environment") holds.
`MIX_ENV` is never set by mise. A sub-shell inherits the agent's environment, which no
longer holds the names.

## R8. Masking side effect

`Redaction.secrets_from_env/1` builds the harness's redaction set from
`System.get_env() ⊕ request.env`. With `RELEASE_COOKIE => false` in the overlay, the
harness no longer redacts the cookie value. The session can no longer see the cookie in its
environment. It could still read the cookie file, which is the accepted limit in the spec's
Assumptions. The orchestrator's own `CredentialMask` is unchanged.
