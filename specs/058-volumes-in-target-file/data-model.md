# Data Model: Volumes in the target file

No store change (schema stays v10). No Elixir struct change: `AppliedVolumes` decodes the same
`AUTONOMOUS_VOLUMES` JSON v1; only its `declaration` value changes (see below).

## Volume entry (`[[volume]]` in `.autonomous.toml`)

Top-level array of tables, sibling of `version` and `[image]`. Optional; absent = no volumes.

| Key | Type | Required | Rule (unchanged from 041 unless noted) |
|-----|------|----------|----------------------------------------|
| `name` | string | yes | `^[a-z0-9][a-z0-9-]*$`, ≤ 63 chars, unique among volumes |
| `path` | string | yes | absolute, normalized, no `:` `,` or control chars; not inside / containing a protected path; not equal to, inside or containing another volume's `path` |
| `env` | table of strings | no | valid name; not reserved (`AUTONOMOUS_*`, `RELEASE_*`, the 041 list) unless allow-listed; value without NUL/CR/LF; not set by an enabled capability; **set by at most one entry across managers and volumes (FR-003, new: both across tables and between two volumes)** |
| `path_dirs` | list of strings | no | each a valid path inside the entry's own `path` |

New rule (FR-004): for every valid manager `path[k]` and valid volume `path`, refuse when the
manager path is inside, equal to, or contains the volume path.

Protected paths at check time (R3): target repository, state root
(`/home/autonomous/.autonomous`), `/workspace`, `/workspace/_build`, `/workspace/deps`, `/app`,
`/home/autonomous/.claude`, `/home/autonomous/.claude.json`,
`/home/autonomous/.claude.host.json`.

## Derived values (unchanged)

- Docker name: `autonomous-<segment>_vol-<name>` (FR-012: existing volumes are reused).
- Labels: `dev.autonomous.kind=user-volume`, `dev.autonomous.segment=<segment>`,
  `dev.autonomous.volume=<name>`.
- Overlay: per agent service (`dev`, `console`, `release`) mounts + environment
  (`AUTONOMOUS_VOLUMES`, `AUTONOMOUS_VOLUME_PATH`, `PATH` prefix). Engine service never.

## Changed values

| Value | Before (041) | After (058) |
|-------|--------------|-------------|
| Declaration source | `${XDG_CONFIG_HOME:-~/.config}/autonomous/targets/<segment>/volumes.toml` | `<target>/.autonomous.toml`, `[[volume]]` |
| `AUTONOMOUS_VOLUMES.declaration` | host file path | `<target>/.autonomous.toml` |
| Overlay file | `<xdg dir>/applied.compose.json` | `$state_root/volumes/<segment>/applied.compose.json` |
| Violation block | `entry <name>: …` / `fix the declaration and retry` | target-file block, keys `volume[n]…` / `fix .autonomous.toml and retry` |
| Location guard (state root, repo, source tree) | refused with exit 2 | removed (FR-013) |

## Host declaration (retired)

`${XDG_CONFIG_HOME:-$HOME/.config}/autonomous/targets/<segment>/volumes.toml`, file or symlink
(dangling included). State machine for a start:

```
target file valid ─► identity (segment) ─► host file present? ── yes ─► refuse, exit 2
                                                  └─ no ─► live check ─► target image ─► volumes plan/apply ─► up
```

`volumes`, `reset-cache`, `stop` never test for it (FR-009a).

## Declared volume vs leftover (unchanged semantics)

- Declared: name in the current `[[volume]]` table; `present`/`absent` from
  `docker volume ls` filtered by kind + segment labels.
- Leftover: a labelled user volume of the segment whose name is not declared (including every one
  when the file is absent or has no `[[volume]]`).
