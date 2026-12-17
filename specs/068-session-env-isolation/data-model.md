# Data model: Session environment isolation (068)

No store change, no schema bump (stays **v12**). No console change. The entities below exist
only in memory, while a session request is built.

## OrchestratorEnv list (`Autonomous.SessionEnv`)

One definition, read by `PhaseRequest` and by the guard tests (FR-002).

| Field | Value |
|---|---|
| `names/0` (fixed) | `MIX_ENV`, `MIX_ARCHIVES`, `PHX_SERVER`, `ROOTDIR`, `BINDIR`, `EMU`, `PROGNAME`, and the 15 release-script names (`RELEASE_ROOT`, `RELEASE_NAME`, `RELEASE_VSN`, `RELEASE_COMMAND`, `RELEASE_PROG`, `RELEASE_MODE`, `RELEASE_COOKIE`, `RELEASE_NODE`, `RELEASE_TMP`, `RELEASE_VM_ARGS`, `RELEASE_REMOTE_VM_ARGS`, `RELEASE_DISTRIBUTION`, `RELEASE_BOOT_SCRIPT`, `RELEASE_BOOT_SCRIPT_CLEAN`, `RELEASE_SYS_CONFIG`) |
| `prefixes/0` | `["RELEASE_"]` |
| `orchestrator_only?(name)` | `name in names()` or `name` starts with a prefix |

Invariants (guarded by tests):

- The list is disjoint from the toolchain defaults: `MIX_HOME`, `HEX_HOME`, `PATH` and any
  `MISE_*` name (Clarification A).
- The list is disjoint from every `Autonomous.Capability` variable, from the
  `AUTONOMOUS_REGISTRY_TOKEN_` prefix, from every harness credential name
  (`HarnessCatalog`), and from the shell-timeout names (`ShellTimeouts`).
- No name is an empty string. Every name matches `^[A-Z_][A-Z0-9_]*$`.

## Declared variable

`{name :: String.t(), value :: String.t()}`, in file order. Sources (R3):

1. manager `env` entries, from `DeclaredEnvironment.current/0` (`managers[].env`);
2. `[[volume]]` `env` entries, from `AppliedVolumes.current/0` (`Volume.env`).

The target file validator forbids the same variable in two places (`setters` rule), so the
two sources never conflict. An unavailable or unparseable source gives `[]`. Only declared
names that are orchestrator-only matter for the overlay. Every other declared name is
inherited exactly as today.

A declared empty string stays an empty string (spec edge case). It is never turned into
"remove".

## Isolation overlay

`SessionEnv.overlay(vm_names :: [String.t()], declared :: [{String.t(), String.t()}]) ::
%{String.t() => String.t() | false}`. This function is pure.

```
for name in names() ∪ {n ∈ vm_names | orchestrator_only?(n)}:
  declared has name with value v  ⇒  name => v
  otherwise                       ⇒  name => false      # unset (R1)
```

## Session launch environment

`SessionRequest.env` changes its type from `%{String.t() => String.t()}` to
`%{String.t() => String.t() | false}`. It is built as:

```
ShellTimeouts.for_deadline(deadline)     # 032, unchanged
|> put_path()                            # 053, unchanged
|> Map.merge(SessionEnv.overlay(Map.keys(System.get_env()), declared))
```

The overlay keys are disjoint from the shell-timeout keys and from `PATH` (invariant above),
so the merge order cannot change either of them. What the agent process receives:

```
container env (as the exec port started)
  − orchestrator-only names (unless declared)
  + declared value for each declared orchestrator-only name
  + shell limits, prefixed PATH (unchanged)
```

## Target file rule change (`scripts/volumes.py`)

`RESERVED_VARIABLES` loses `MIX_ENV` (R4). The `RELEASE_` prefix and `PHX_SERVER` stay
reserved. This affects manager `env` and `[[volume]]` `env` alike, because both use
`reserved_reason/1`. The validator's other rules don't change.
