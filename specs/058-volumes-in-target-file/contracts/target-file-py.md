# Contract: `scripts/target_file.py` CLI (058)

Stdlib, python >= 3.11, host-only. Every human line on stderr unless stated.

```
target_file.py check   --repo <abs> [--print-capabilities]
target_file.py volumes plan   --repo <abs> --context <json> [--write-overlay <path>] [--records]
target_file.py volumes show   --repo <abs> --context <json> [--present <json list>]
target_file.py volumes select --repo <abs> [--volume <name>]...
```

## `check` (changed)

As 052/055, plus the `[[volume]]` rules and the two cross-table rules
(`contracts/target-file-volumes.md`). Check-time context: `repo`, default state root, capability
variables from `[image.capabilities]`, manager setters and manager paths. Exit 0 / 2.

## `volumes plan` (moved from `volumes.py plan`)

Reads `[[volume]]` from `<repo>/.autonomous.toml`. Validates the volume table only (exit 2 with the
block on a violation). No entries ⇒ no output, exit 0, nothing written. Otherwise:

- `--records`: stdout tab-separated records, unchanged from 041:
  `volume\t<name>\t<docker name>\t<path>\t<n variables>\t<n path dirs>` and `notice\t<text>`.
- without `--records`: stdout JSON `{volumes, notices[, overlay]}`, unchanged.
- `--write-overlay`: writes the overlay (0600, parent 0700, atomic). `AUTONOMOUS_VOLUMES.declaration`
  = `<repo>/.autonomous.toml`.

Context JSON: `segment` (required), `uid`, `gid`, `image_env` — as 041. `repo` is taken from
`--repo`; `worktree_root`, `capability_vars` are no longer read.

## `volumes show` (moved from `volumes.py show`)

stdout, exit 0 when valid:

```
autonomous: declaration <repo>/.autonomous.toml
autonomous: volume <name>  <path>  present|absent
autonomous:   <VAR>=<value>
autonomous:   PATH += <dir>
autonomous: volume <short>  kept, not declared — remove with: docker volume rm <docker name>
autonomous: declaration valid (<n> volume(s))
```

File absent: `autonomous: <repo> has no .autonomous.toml; no declared volumes`, then the leftover
lines, exit 0. File present, no `[[volume]]`: `autonomous: declaration <repo>/.autonomous.toml`,
`autonomous: no declared volumes`, leftover lines, exit 0. Volume violation: the declared/leftover
lines, then the block (stdout as today), exit 2. The 041 hint `create one with --init` is gone.

## `volumes select` (moved from `volumes.py select`)

Validates the volume table (full FR-002 rules, not names only as in 041). Prints the selected
declared names, one per line, in declaration order; no `--volume` selects all. Unknown name:
`autonomous: volume <n> is not declared; declared: <list|none>`, exit 2. Absent file or no entries:
no output, exit 0 (the wrapper prints `no declared volumes`).

## `scripts/volumes.py`

Library only. Kept: constants, `volume_name`, `volume_labels`, `protected_labelled`,
`check_python`, `path_problem`, `reserved_reason`, `inside`, `NAME_RE`, `VAR_RE`, `NAME_MAX`,
`validate` (index keys, context fields of research R7), `plan`, `overlay`, `write_private`,
`select`. Removed: `parse` (TOML reading), `render_violations`, `entry_label`, `starter`, the
argparse CLI and `main`. Running `python3 scripts/volumes.py` exits 2 with
`autonomous: volumes.py is a library; use target_file.py volumes`.
