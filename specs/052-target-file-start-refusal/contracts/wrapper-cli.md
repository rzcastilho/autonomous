# Contract: Wrapper CLI changes (`scripts/autonomous`)

Extends `specs/041-user-defined-volumes/contracts/wrapper-cli.md` and
`specs/049-ci-cd-pipeline/contracts/wrapper-published.md`. Existing exit codes
keep their meaning.

## New exit code

`83` — the target checkout has no `.autonomous.toml`. Recorded in the header
comment of `scripts/autonomous` beside 75–82, and in `docs/container.md`.

Message (stderr):

```text
autonomous: <target> has no .autonomous.toml; create it with: scripts/autonomous init --target <target>
```

## Changed: `shell` / `console` / `release` start sequence

New and moved steps marked ★.

1. Option and grammar checks (2, 79) — unchanged.
2. Compose v2 check (3) — unchanged.
3. `resolve_target` (2, 4) — unchanged.
4. ★ `release --published` only: host identity is root → 80 (moved out of
   `published_preflight`, same message).
5. ★ `target_file_check`:
   - `.autonomous.toml` absent (`! -e` and `! -L`) → 83;
   - `python3` not on `PATH` → 2, `.autonomous.toml needs python3 >= 3.11 (tomllib)`;
   - `python3 scripts/target_file.py check --repo "$target"`; non-zero → exit
     with its code (2); warnings pass through to stderr.
6. Published: `docker pull` (81/82/1) and label check (80); otherwise
   `require_image` (5) — unchanged.
7. Identity lookup, engine preconditions, volumes, live check, port, engine,
   start — unchanged.

Before step 6 the wrapper makes no `docker` call other than the existing
read-only `compose version` and `info` queries. A refusal at steps 3–5 leaves no
image, container, network, volume or store record.

Valid file: the rest of the start is byte-identical to today (no new output
except drift warnings).

## Unchanged commands

`build`, `stop`, `port`, `viewer`, `remote`, `rpc`, `reset-cache`, `volumes`,
`test`: never read the file; same output and exit code with or without it.

## Usage text

No new option. The header comment gains `83 target has no .autonomous.toml
(feature 052)`.
