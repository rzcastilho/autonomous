# Research: Declared environment in the console

The spec left three choices to planning: the data layout, the variable name and
the delivery mechanics (JSON tentative). There is no open NEEDS CLARIFICATION.

## R1 — Who produces the data: `target_image.py ensure --declared-out <file>`

**Decision**: `ensure` gains a required-by-the-wrapper option `--declared-out <file>`.
After it has computed the `Plan` (same `load_target_file` call, same tag), and on
both the reuse path and the successful build path, it writes the declared
environment JSON to that file (atomic, mode 0600, parent 0700) **before** it
prints the tag on stdout. On a failed build (exit 84) or any other non-zero exit
it writes nothing and removes a stale file at that path. Without the option it
behaves exactly as in 053 (tests and direct calls stay valid).

**Rationale**: FR-004 requires the tag in the data to be the tag printed at start.
Producing both from one `Plan` object makes that true by construction. The spec
assumption "does not parse the file a second time" holds: no new parse, no new
script. `ensure`'s stdout contract ("the image tag, exit 0 only") stays intact.

**Alternatives considered**:
- *A new `target_image.py describe` subcommand*: a second load of the file, and
  the tag would be recomputed (equal in practice, but no longer equal by
  construction).
- *Print the JSON on a second stdout line*: breaks the 053 stdout contract and
  needs line splitting in `sh`.
- *Produce it from `target_file.py check`*: `check` runs before the base image
  is resolved, so it cannot know the tag.
- *Bake the JSON into the image (file or label)*: fixed for the container's life
  for free, but it changes generated image content (generator version bump,
  every target rebuilds once) and the spec requires wrapper delivery "the same
  way the applied volume declaration already travels".

## R2 — File location

**Decision**: `$HOME/.autonomous/target-images/<segment>/declared.json`, next to
`build.log` and `build.lock` (053). Written under the segment lock `ensure`
already holds. `stop --purge` removes the segment's target images only (053), not
this directory, as for `build.log`; the file stays and is overwritten at the next
start. It is never read except right after it is written, so a stale copy can
never reach a container.

**Rationale**: an existing owner-only, per-segment directory; the lock already
serialises concurrent same-target starts, so two starts never interleave a
write and a read of the same file. The file is also a receipt an operator can
open on the host.

**Alternatives considered**: a `mktemp` file removed after the read — loses the
receipt and adds cleanup paths for every exit.

## R3 — Variable name and transport into the container

**Decision**: `AUTONOMOUS_DECLARED_ENV`. `target_image_ensure` reads the file
(`AUTONOMOUS_DECLARED_ENV="$(cat "$file")"`) and exports it.
`compose.target-image.yaml` gains `AUTONOMOUS_DECLARED_ENV:` (null value) in the
`environment` map of `dev`, `console` and `release`. A null-valued map entry is
resolved from the Compose process environment and is never interpolated.

**Rationale**: the overlay is already added exactly when the target image is used,
which is exactly when the data exists (every `shell|console|release` start). A
name-only passthrough avoids Compose `$` interpolation entirely: manager `env`
values may legally contain `$` (052 allows any string without NUL/CR/LF), and a
value interpolated into a compose file would be mangled. Nothing is added to the
env of `build|stop|port|viewer|remote|rpc|reset-cache|volumes|test` (FR-019),
because none of them calls `target_image_ensure`.

**Alternatives considered**:
- *A JSON overlay file like 041's `applied.compose.json`*: the value would sit in
  a Compose file and be subject to `$` interpolation (041 sidesteps this only
  because its own values are validated paths). Escaping `$`→`$$` is one more
  rule to get right for no gain.
- *`${AUTONOMOUS_DECLARED_ENV}` interpolation in the overlay*: substituted values
  are not re-interpolated, so it would work, but an unset variable would deliver
  an empty string instead of nothing; the passthrough form leaves it unset.
- *Mount the file into the container*: one more bind mount and one more path to
  keep out of sessions; env travels the way 041 established.

Verification: the smoke row (quickstart §4) reads the variable inside the VM from
a manager `env` value containing `$`. Fallback if a Compose version mishandles
the null map value: the list form `- AUTONOMOUS_DECLARED_ENV` (same semantics);
this requires converting that overlay's `environment` blocks to list syntax.

## R4 — Keeping it out of every session; fixed for the VM's life

**Decision**: `config/runtime.exs`, at top level next to the 048 `publish_env`
capture and outside the `:test` gate, reads `AUTONOMOUS_DECLARED_ENV`, deletes it
from the OS environment, and stores the raw string (or `nil` for unset/empty) as
`config :autonomous, :declared_environment`. `DeclaredEnvironment.current/0`
reads only that app-env key.

**Rationale**: agent sessions inherit the VM's OS environment (`session_env_inheritance_test`).
FR-007 says no part of the data reaches a session; deleting the variable before
`erlexec` starts guarantees that, with the same proven mechanism as 048.
Capturing once at boot also gives FR-005 for free: the value cannot change while
the VM lives, and `continue_run/1`/`resume/2` never read the file (nothing in
`lib/` reads `.autonomous.toml`). The launch env built by `PhaseRequest` is not
touched at all.

**Alternatives considered**: leave the variable in the OS env (as 041 does with
`AUTONOMOUS_VOLUMES`) — every session would inherit the whole declaration,
violating FR-007/SC-006; filter it in `PhaseRequest` — the launch env cannot
unset an inherited variable without changing the launch env (053 established
the launch env only adds).

Note: in the dev `shell` the operator's interactive shell still has the
variable; only the VM it starts removes it. An interactive `claude` started by
hand in that shell is not an orchestrator session (Principle III).

## R5 — JSON layout v1

**Decision**: see [contracts/declared-environment.md](contracts/declared-environment.md).
Top level: `version` (1), `tag`, `apt` (strings), `managers` (objects with
`name`, `files`, `path`, `env` as `[[name, value], …]`), `setup_count`
(non-negative integer). The producer always writes every key (empty lists when
the file omits them) and never writes command text (`install`, `run`, `setup`).
`env` is a list of pairs, not an object, so the declared order survives JSON
decoding in Elixir (maps are unordered), matching 041's `env` shape.

**Rationale**: FR-002/FR-003; order kept for FR-011; same pair shape as
`AUTONOMOUS_VOLUMES` so readers of both recognise it.

## R6 — Decoder strictness

**Decision**: `DeclaredEnvironment.parse/1` returns
`{:ok, %DeclaredEnvironment{}}` or `{:error, reason}` and never raises.
Unavailable: `nil`/`""` (not delivered), invalid JSON, a non-object top level,
`version` ≠ 1 (named), and a missing or wrongly typed required part (named by
key). Required: `version`, `tag` (non-empty string), `apt`, `managers`,
`setup_count`; per manager `name` (string). Per manager `files`, `path`, `env`
default to `[]` when absent and are unavailable when present with a wrong type.
Unknown keys at any level are ignored (FR-010). No partial result is ever
returned (FR-013).

**Rationale**: mirrors `AppliedVolumes.parse/1`, with named reasons so the
"unavailable" line tells the truth about why (Principle VII). Defaulting the three
optional manager lists keeps hand-written test data short without weakening the
"no hole" rule — a list absent means "none declared", which is what the producer
means by `[]` too.

## R7 — Masking

**Decision**: `ConfigLive` calls `CredentialMask.pairs()` once per mount (the edge
read, which includes the boot-captured publishing tokens) and passes the pairs to
the pure `DeclaredEnvironmentView.state/2`, which applies `CredentialMask.mask/2`
to each manager `env` value. Names, tag, packages, files and path directories are
not masked. No new rule (clarification 2026-11-22).

**Rationale**: FR-011; keeps the view pure and testable with explicit pairs.

## R8 — Rendering

**Decision**: one new private component `declared_environment_group/1` in
`ConfigLive`, placed directly before the volumes group, built from existing
classes only (`form-panel`, `record-block-fields`, `backlog-table`,
`config-instance-id`, `config-toggle-sub`). Unavailable is a status line, not a
`form_refusal` (an instance started outside the wrapper is a known, legitimate
degraded mode, not an error the operator must fix). Machine values (tag, package
names, file names, paths, `NAME=value`) are mono via `config-instance-id`. Lists
are one value per `div`, never truncated. See
[contracts/configuration-group.md](contracts/configuration-group.md).

**Rationale**: FR-012–FR-017; no new token or literal, so the design contract
guard needs no exception (SC-005). Unlike the volumes group, this group is never
hidden: on the supported runtime the data is always present, so its absence is
information.

**Alternatives considered**: hide the group when absent (as 041 does) — the
spec requires an explicit "unavailable" (US2).
