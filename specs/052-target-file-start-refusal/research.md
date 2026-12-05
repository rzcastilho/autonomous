# Research: Target file and start refusal

No `NEEDS CLARIFICATION` remained in Technical Context. The decisions below fix
the open design points against the current code (`scripts/autonomous`,
`scripts/volumes.py`).

## R1. Where the validator lives

- **Decision**: new `scripts/target_file.py`, stdlib only, one subcommand
  `check --repo <path>`. It loads `scripts/volumes.py` as a sibling module by
  file path (`importlib.util.spec_from_file_location` relative to `__file__`)
  and reuses `reserved_reason`, `VAR_RE`, `path_problem` and `check_python`.
- **Rationale**: FR-008 and the Assumptions require the volume rules for
  reserved variables. Loading by path works under `python3 -I` (tests) and
  without it (wrapper); a plain `import volumes` does not work under `-I`.
- **Alternatives**: add a subcommand to `volumes.py` (mixes two files with
  different lifetimes; the volume file moves into the target file later and
  `volumes.py` will shrink). Copy the rules (two lists drift). Validate in
  Elixir (needs a running image; FR-014 forbids any container first).

## R2. Missing-file check in shell, the rest in Python

- **Decision**: the wrapper tests `[ -e "$f" ] || [ -L "$f" ]` on
  `$target/.autonomous.toml`. Absent → `die 83`. Present (including a dangling
  symlink, a directory, an unreadable file) → `target_file.py check`, which
  reports the violation and exits 2.
- **Rationale**: 83 needs no Python, so a host without Python 3.11 still gets
  the more useful 83 when the file is missing. Every other case is a violation
  (spec Edge Cases) and belongs with the rest of the rules.
- **Alternatives**: Python decides 83 too (then a too-old Python masks 83 with 2).

## R3. Position in the start sequence (FR-014a)

Current `console|release` order: `resolve_target` (4) → `published_preflight`
(root 80, `docker pull` 81/82/1, label 80) or `require_image` (5) →
`lookup_identity` (transient `docker compose run --rm`: creates a container and
network) → engine preconditions → `volumes_prepare` (2) → live check (75) → …

- **Decision**: call `target_file_check` immediately after `resolve_target` in
  `shell` and in `console|release`. Split the root check out of
  `published_preflight` into `published_identity_check`, called before
  `target_file_check`; the pull and label check stay in `published_preflight`,
  after it. Resulting order:
  1. option and grammar checks at parse time (2, 79) — unchanged;
  2. Compose version (3) — unchanged, global, creates nothing;
  3. `resolve_target` (2 when `--target` missing, 4);
  4. published only: host is root (80);
  5. **target file: 83 missing, 2 invalid (or Python too old), warnings**;
  6. `docker pull` (81/82/1), label check (80) or `require_image` (5);
  7. identity lookup, engine preconditions (5), volumes (2), live check (75),
     port (76), engine up (77/78), start.
- **Rationale**: FR-014 forbids any container before validation, and
  `lookup_identity` creates one. Putting the check right after the target is
  resolved gives one call site per command. `require_image` (5) creates
  nothing; placing the file check before it means an operator with neither
  image nor file learns about the file first. The spec does not order 5, so
  the simpler single call site wins.
- **Alternatives**: after `require_image` (two call sites in `console|release`
  because of the published branch; no gain).
- **Note**: the wrapper's global `mkdir -p ~/.autonomous _build deps` runs
  before every command today. These are host directories, not images,
  containers, networks, volumes or store records; unchanged.

## R4. Commands that do not require the file

- **Decision**: only `shell`, `console`, `release` call `target_file_check`.
  `build`, `stop`, `port`, `viewer`, `remote`, `rpc`, `reset-cache` (FR-018)
  and also `volumes` and `test` (not named in the spec) do not.
- **Rationale**: `volumes` inspects the host-only volume file and starts no
  session; `test` runs the orchestrator's own suite, not a target.

## R5. "Differs from its committed version" (FR-019)

- **Decision**: for each file (the target file, then each manager `files`
  entry in declaration order, de-duplicated), the file differs when
  `git -C <repo> ls-files --error-unmatch -- <path>` fails (untracked, or no
  commit yet) or `git -C <repo> diff --quiet HEAD -- <path>` exits non-zero
  (working tree or index differs from `HEAD`). Warnings are printed only when
  the file is valid (FR-019 says "a valid `.autonomous.toml`").
- **Rationale**: `HEAD` is "its committed version". Comparing the working tree
  to `HEAD` covers both staged and unstaged edits with one call.
- **Alternatives**: compare to the index (`git diff --quiet`) — a staged but
  uncommitted edit would pass silently.

## R6. Violation keys and output

- **Decision**: keys are dotted paths with 1-based list indexes:
  `version`, `image`, `image.apt[2]`, `image.setup[1]`, `image.manager[1].name`,
  `image.manager[2].files[1]`, `image.manager[1].env.FOO`. Unknown top-level
  tables/keys are named as written (`capabilities`, `token`). Output reuses the
  volume layout (header with count, one line per violation, closing line). A
  parse error has no key (spec Edge Cases). Duplicate (key, cause) pairs are
  dropped.
- **Rationale**: 1-based matches `volumes.py` (`#1`). Exact wording was left to
  planning by the spec; the format is fixed in
  [contracts/target-file-format.md](contracts/target-file-format.md).

## R7. Value rules taken from existing code

- `image.apt`: the regex of `add_apt` in `scripts/autonomous`
  (`^[a-z0-9][a-z0-9+.-]+(:[a-z0-9-]+)?(=[A-Za-z0-9.+~:-]+)?$`). The Python copy
  is guarded by a test that reads both files and compares the pattern text.
- `env` names: `VAR_RE` + `reserved_reason` from `volumes.py`; values must be
  strings without NUL, CR or LF (same as volumes).
- `path` entries: `path_problem` from `volumes.py` (absolute, normalized, no
  `:` `,` or control characters). Stricter than "absolute", but `:` would split
  `PATH` and the rule already exists.
- `name`: `^[a-z0-9][a-z0-9-]*$`, at most 63 characters, unique (same as a
  volume name).
- `files`: relative, no drive prefix (`^[A-Za-z]:`), no backslash, equal to
  `posixpath.normpath` of itself, not `.`; `realpath(repo/entry)` inside
  `realpath(repo)`; a regular file. The same containment applies to
  `.autonomous.toml` itself (a symlink out of the repo is a violation).
- Command strings (`setup`, `install`, `run`): non-empty strings without CR,
  LF or NUL.
- `version`: an `int` that is not a `bool`, equal to `1`.

## R8. Python version

- **Decision**: `target_file.py` calls `check_python()` first; too old →
  `autonomous: .autonomous.toml needs python3 >= 3.11 (tomllib); found X.Y.Z`,
  exit 2. No `python3` on the PATH → wrapper `die 2` naming the requirement.
- **Rationale**: same message and code as `volumes.py` (spec Edge Cases).

## R9. Existing tests and smoke targets

- **Decision**: `container_volumes_cli_test`, `container_engine_cli_test` and
  `container_published_cli_test` write `version = 1` into their temp repo in
  setup (a helper in `TargetFileCase`). `container-smoke.sh` `make_target`
  writes and commits the same file. `container_remote_cli_test` starts nothing
  that requires the file and is left alone.
- **Rationale**: without it every start in those tests exits 83.

## R10. Constitution 9.0.0

- **Decision**: MAJOR. Replace the III bullet "there is no target-repo pack …
  MUST NOT depend on one" with: the orchestrator reads exactly one file,
  `.autonomous.toml`, from the operator's `--target` checkout only (never a
  feature worktree); a start against a target without it is refused; the
  orchestrator still writes no configuration into a target or its worktrees,
  except through an operator-invoked `init` that proposes the file as a pull
  request. Add a 9.0.0 rationale paragraph. Prepend the Sync Impact Report.
- **Rationale**: a MUST NOT is removed (no dependency) and a new refusal is
  added; same class as 8.0.0.
