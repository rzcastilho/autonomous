# Contract: `[[volume]]` in `.autonomous.toml`

Extends `specs/052-target-file-start-refusal/contracts/` (format, block, exit codes) and
`specs/055-capabilities-in-target-image/contracts/target-file-capabilities.md`.

## Format

```toml
version = 1

[image]
apt = ["build-essential"]

[[image.manager]]
name = "mise"
install = ["curl -fsSL https://mise.run | sh"]
run = ["mise install"]
path = ["/opt/toolchain/mise/shims"]

[[volume]]
name = "go-cache"
path = "/var/lib/autonomous/volumes/go-cache"
path_dirs = ["/var/lib/autonomous/volumes/go-cache/bin"]
[volume.env]
GOCACHE = "/var/lib/autonomous/volumes/go-cache/build"
GOMODCACHE = "/var/lib/autonomous/volumes/go-cache/mod"
```

`TOP_KEYS` becomes `version`, `image`, `volume`. Any other top-level key stays `unknown key` /
`unknown table`.

## Violation lines

All lines use the 052 block: header `autonomous: <path>: <n> problem(s)`, one
`autonomous:   <key>: <reason>` line each, closing
`autonomous: nothing was started; fix .autonomous.toml and retry`, exit 2. Order: version, top-level
keys, `[image]` (as today), then volumes in entry order, then the cross-table rules per volume.

| Key | Reason |
|-----|--------|
| `volume` | `must be an array of tables` |
| `volume[n].<k>` | `unknown key` / `unknown table` |
| `volume[n].name` | `is required` · `must be a string` · `must be a lowercase slug of at most 63 characters` · `<name> is declared more than once` |
| `volume[n].path` | `is required` · `<path_problem>` (041 wording) · `<p> is inside <prot> (<what>)` · `<p> contains <prot> (<what>)` · `<p> is also volume[m].path` · `<p> is nested in volume[m].path (<q>)` · `<p> contains volume[m].path (<q>)` |
| `volume[n].path` | FR-004: `<p> would hide image.manager[m].path[k] (<q>)` when q is inside or equal to p · `<p> is inside image.manager[m].path[k] (<q>)` when p is strictly inside q |
| `volume[n].env` | `must be a table of strings` |
| `volume[n].env.<VAR>` | `is not a valid variable name` · `<reserved reason>` · `value must not contain NUL, CR or LF` · `<VAR> is set by image.capabilities.<cap>` · `<VAR> is already set by image.manager[m]` · `<VAR> is already set by volume[m]` |
| `volume[n].path_dirs` | `must be a list of strings` |
| `volume[n].path_dirs[k]` | `<path_problem>` · `<d> is outside the entry's own path <p>` |

A rule between two entries is reported once, on the later entry (managers come before volumes).
Path comparisons use only values that passed `path_problem`.

## Commands that read only `[[volume]]` (FR-007a)

`target_file.py volumes plan|show|select` read the same file with the same reader. They validate
the volume table with an empty cross-table context (no `capability_vars`, `setters`,
`manager_paths`), ignore `version` and every other table, and print the same block (header lists
only volume violations). A missing file means no declaration. A file that is not TOML (or not
readable, not UTF-8, a directory, a symlink resolving outside the repository) is reported as in
`check`.
