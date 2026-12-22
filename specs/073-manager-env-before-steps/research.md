# Research: Manager environment in effect during its own steps

All Technical Context items were resolvable from the repository; no NEEDS CLARIFICATION remained.

## R1 — Where the order is decided

**Decision**: Change only `generate/4` in `scripts/target_image.py`: per manager, emit `ENV <env>` then
`ENV PATH="<path>:${PATH}"` **before** the `install` loop (today they follow the `run` loop).

**Rationale**: `generate/4` is the single producer of the target Dockerfile. `init`'s proof build
(061 check 3) calls `target_image.py ensure`, so FR-010 follows with no separate change. Nothing in
`lib/` reads `.autonomous.toml` or the Dockerfile.

**Alternatives considered**:
- Inline `env` words and a `PATH=` prefix into each manager `RUN` exec form (`/usr/bin/env K=V … PATH=…`)
  and keep the trailing `ENV` lines. Rejected: duplicates every value per step, `PATH=` inside `env`
  cannot expand `${PATH}` without a shell wrapper, and the exec-form JSON changes for every step.
- Apply `env`/`path` between `install` and `run` only. Rejected: spec Assumption 2 and acceptance
  scenario 1.3 require them during `install` too (an installer reads e.g. `MISE_INSTALL_PATH`/`CARGO_HOME`).

## R2 — Final environment is provably unchanged (FR-003, FR-004, SC-002)

**Decision**: No compensating change needed.

**Rationale**:
- `q/1` escapes `$` in every manager `env` value, so an `ENV K="…"` never expands another variable:
  its value does not depend on where it sits.
- Manager `ENV PATH="<dirs>:${PATH}"` lines only prepend; the instructions moved past (manager `RUN`,
  `COPY`, `WORKDIR`) never set `ENV`. Relative order of every `ENV` line across managers, capabilities
  (which come first) and the closing `AUTONOMOUS_TARGET_PATH` is unchanged, so the final `PATH` is
  B's dirs, A's dirs, base (+ capability suffixes) exactly as today.
- `PATH` and `HOME` are reserved names (`volumes.py RESERVED_VARIABLES`) refused in manager `env`, so a
  manager cannot override them; each `RUN` still forces `HOME=/opt/autonomous/home` via `/usr/bin/env`.

**Alternatives considered**: An image-level `docker inspect` comparison in CI. Kept as a quickstart
manual check only; the unit-level proof is a Dockerfile assertion on the sequence of `ENV` lines.

## R3 — Step numbering and printed labels (FR-008)

**Decision**: Keep `counted=False, step=False` for the moved `ENV` lines.

**Rationale**: `Dockerfile.add` does not count `ENV` for BuildKit ordinals, so the BuildKit step table
(`{3,"packages…"}, {4,"mise: curl…"}, {7,"mise: mise install"} …`) is identical. Legacy ordinals count
every instruction but are recomputed from the same table, so mapping stays correct. No new printed step.

## R4 — Forcing the one-time rebuild (FR-007, SC-003)

**Decision**: Raise `G` (generator version) from `1` to `2` in `scripts/target_image.py`.

**Rationale**: The comment on `G` says to raise it whenever the generated shape changes. `G` is in
`inputs`, hence in the hash and tag, so every target (with or without manager `env`/`path`) gets a
new tag once. The start line already reads `building (changed: image recipe)` for a generator-only
change (existing test `a new generator version alone reads as image recipe`). Next start reuses.

**Alternatives considered**: Bump only for targets that declare `env`/`path`. Rejected: spec US3 and
Key Entities state every target rebuilds once; conditional versioning would need a second hash rule.

## R5 — Missing `path` directory at `install` time

**Decision**: No `mkdir` of `path` entries.

**Rationale**: A non-existent directory in `PATH` is ignored by `/bin/sh` lookup; Docker `ENV` does not
check existence. The closing `permissions check` still runs over each entry after `setup`, as today.

## R6 — Documentation and contract

**Decision**: Amend the normative order in `specs/053-target-image-build/contracts/target-image.md`
(per-manager block), `docs/container.md` "Layers" bullet, and add a short "behaviour change" note to
`docs/runbook.md` (one rebuild, workaround can be dropped). Add a CLAUDE.md feature section.

**Rationale**: FR-006 and US3 acceptance 2. The 053 contract is amended in place with a dated note
naming 073 (precedent: later features annotating earlier contracts), since the contract describes the
current generator.

## R7 — Constitution

**Decision**: No amendment. Principle III limit (5) (declared commands run only inside the image build,
as root, no host path/credential beyond the registry secret) is untouched; the declaration surface is
unchanged; only order within the build changes.
