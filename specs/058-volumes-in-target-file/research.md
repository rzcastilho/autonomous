# Research: Volumes in the target file

No `NEEDS CLARIFICATION` remained in the Technical Context. Each item below records a design
decision taken from the current code (`scripts/volumes.py`, `scripts/target_file.py`,
`scripts/autonomous`) and the spec.

## R1 — One reader of `.autonomous.toml`: volume commands move into `target_file.py`

**Decision**: `scripts/target_file.py` gains a `volumes` subcommand group (`plan`, `show`,
`select`) and keeps `check`. `scripts/volumes.py` becomes a library only (rules, naming,
labels, plan, overlay, select); its CLI (`plan|show|init|select --declaration`) is removed.

**Rationale**: The file is already read, size/symlink/UTF-8 checked, parsed and rendered by
`target_file.py` (`read_text`, `parse`, `Violations`, `render_violations`). A second reader in
`volumes.py` would duplicate those checks or import `target_file.py` back (a cycle, since
`target_file.py` loads `volumes.py`). One reader keeps one violation format, one closing line and
one exit code (FR-005, FR-007a).

**Alternatives considered**: (a) keep the `volumes.py` CLI and point `--declaration` at
`.autonomous.toml` — rejected: its parser refuses every top-level key except `volume`, and its
render uses a different block (`entry <name>: …`, closing `fix the declaration and retry`).
(b) Move the reader helpers into `volumes.py` — rejected: the helpers are about the target file,
not about volumes.

## R2 — Full validation runs inside `target_file.py check`, before anything exists

**Decision**: `check` validates `[[volume]]` together with `[image]` in one pass, so all
violations, including the two cross-table rules (FR-003, FR-004), come out in one block at
wrapper step 5 (before the pull, identity lookup, target image, container, network or volume).

**Rationale**: The validation context the rules need is known at that step: the target
repository path (the same inside and outside the container), the state root (fixed default
`/home/autonomous/.autonomous`, the value the wrapper already uses today since it never passes
`state_root`), the capability variables (computed in `check` itself from `[image.capabilities]`),
and the manager entries (same file). The one context value not known yet is the worktree root,
covered by R3. The image environment is needed only to compose `PATH` and print override notices,
which is planning, not validation; planning stays after the target image build, as today.

**Alternatives considered**: validate after the identity lookup with the full 041 context —
rejected: it splits SC-004's single pass into two blocks, and on `--published` it would run after
the pull.

## R3 — The worktree-root protected path is covered by the state root

**Decision**: The check-time context omits `worktree_root`. No rule is dropped.

**Rationale**: `Layout.worktree_root/2` is `<autonomous_root>/worktrees/<segment>` and
`Config.autonomous_root/0` is `~/.autonomous`, which is `/home/autonomous/.autonomous` in the
container: the worktree root lies under the state root. A path that is inside or contains the
worktree root lies on the same ancestor chain as the state root, so it is already inside or
contains the state root and is refused with the "orchestrator state root" reason. `volume_name`,
labels and the protected list for every other entry stay unchanged.

**Alternatives considered**: protect `<state_root>/worktrees` as a pattern — rejected: redundant
for the same reason.

## R4 — Host-file detection runs right after the identity lookup

**Decision**: A new shell step in `scripts/autonomous` (`host_volumes_refusal`) runs for
`shell|console|release` right after the segment is known and before `live_check`,
`target_image_ensure`, `engine_preconditions`, `volumes_prepare` and any `docker volume`/`up`.
It tests `${XDG_CONFIG_HOME:-$HOME/.config}/autonomous/targets/<segment>/volumes.toml`
(`-e` or `-L`) and exits 2 with the block in `contracts/wrapper-cli.md`. No Python.

**Rationale**: The file is per segment (spec edge case: another segment's file is ignored), and
the segment is derived in Elixir by the image (`lookup_identity`; the wrapper never recomputes it,
a 031 rule). The identity lookup is an ephemeral `run --rm` container that leaves nothing behind,
the same allowance spec 053 made for the target image build. On `--published` the base image is
already pulled at that point: the pull is the start's base-image resolution, not an image built for
the target, so FR-010's "no image is created" reads as "no target image, container, network or
volume remains". This is noted in the quickstart so the reviewer can check it.

**Alternatives considered**: (a) compute the segment in shell or Python before the pull —
rejected: duplicates an Elixir-owned contract. (b) refuse when any `targets/*/volumes.toml` exists —
rejected: contradicts the "other segment is ignored" edge case.

## R5 — Applied overlay moves to the state root

**Decision**: `volumes_apply` writes the Compose overlay to
`$state_root/volumes/<segment>/applied.compose.json` (owner-only, atomic, as today) instead of next
to the retired host file. A 041 `applied.compose.json` left in the old XDG directory is ignored,
never removed (same policy as other leftovers of retired surfaces).

**Rationale**: The XDG directory existed only to hold a private declaration out of session reach.
With the declaration tracked in the target, nothing private remains: the overlay carries the same
data as `AUTONOMOUS_VOLUMES`, which every agent service already sees. `$state_root/<kind>/<segment>/`
is the layout 053 uses (`target-images/<segment>/`).

**Alternatives considered**: keep writing to the XDG directory — rejected: it keeps a "retired"
directory alive and would mislead an operator who deletes it as told.

## R6 — Violation keys follow the target-file format

**Decision**: Volume violations use dotted keys with 1-based indexes, like `image.manager[n]`:
`volume`, `volume[n].name`, `volume[n].path`, `volume[n].env.<VAR>`, `volume[n].path_dirs[k]`,
`volume[n].<unknown>`. A rule between two entries is reported once, on the later entry, and the
reason names the earlier one (`… is already set by image.manager[2]`). Exact reasons are in
`contracts/target-file-volumes.md`.

**Rationale**: FR-005 requires the target-file refusal (exit 2, closing line). Mixing two line
formats in one block would make the output harder to read. Index keys also name entries whose
`name` is invalid, which the 041 label (`#<index>`) did separately.

## R7 — Cross-table rules live in `volumes.validate` through the context

**Decision**: `volumes.validate(entries, ctx)` takes three optional context fields:
`capability_vars` (exists today), `setters` (`{VAR: "image.manager[m]"}`) and `manager_paths`
(`[(key, path)]`). `check` fills them from the manager pass; `volumes show|select|plan` pass none,
so they validate the volume table only (FR-007a).

**Rationale**: One rule set, one function; the volume-only commands get the same rules minus the
tables they must ignore. FR-004 compares only paths that passed `path_problem`. Equality counts as
"inside" (spec edge case). Managers are checked before volumes, so on a duplicate variable the
violation lands on the volume entry. A variable set by two volumes is new too (041 had no such
check): it is reported on the later volume (`… is already set by volume[m]`) and needs no context,
so the volume-only commands enforce it as well.

## R8 — Image tag and declared environment are untouched

**Decision**: No change to `scripts/target_image.py` or `declared.json`.

**Rationale**: `target_image.py` hashes only the normalized `[image]` table and the manager
`files` bytes (`doc.get("image", {})`); a top-level `[[volume]]` never enters the plan, so FR-008 /
SC-005 hold by construction. A guard test asserts it (tag equal before and after a volume edit).

## R9 — Constitution: Principle III limit (6) forbids the file naming a mount

**Decision**: Amend the constitution 11.0.0 → 12.0.0 (MAJOR, same class as 9.0.0–11.0.0): add
limit (7) to Principle III allowing the file to declare named volumes, and narrow (6)'s "MUST NOT
name … a mount" to the capability recipes. Text in `plan.md` Constitution Check.

**Rationale**: A `[[volume]]` entry names a container mount path. Limit (6) currently says the
file "MUST NOT name a device, a privilege, a mount, or recipe content". The amendment keeps the
safety intent: only orchestrator-created, labelled named volumes, at validated non-protected
container paths, mounted into agent services only (never the engine sidecar, never a host path,
never a bind mount).

## R10 — Sessions can edit the file but cannot change what a start reads

**Decision**: No new guard. Limit (1) already holds: the orchestrator reads `.autonomous.toml`
from the operator's `--target` checkout only.

**Rationale**: 041 kept the declaration host-only so a session could not change its own mounts. A
session that edits `.autonomous.toml` edits its feature worktree, which no start reads; the change
reaches the operator checkout only through a merged PR a human reviewed. The volume command
`volumes --init` goes away with the host file (FR-011).
