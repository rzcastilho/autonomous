# Contract: `scripts/autonomous` changes (058)

## Start sequence (`shell | console | release`)

Unchanged order from 052/053/055 with one new step, **6a**:

1. options / grammar (2, 79) — `volumes --init` now refused here (below)
2. compose version (3)
3. `resolve_target`
4. `published_identity_check` (80, `--published` only)
5. `target_file_check` (83 absent; 2 any violation — now including `[[volume]]` and the
   cross-table rules)
5a. `capabilities_apply`
5b. pull + label (`--published`) or `require_image`
6. identity lookup (ephemeral `run --rm`) ⇒ `segment`
6a. **`host_volumes_refusal`** (new, exit 2)
7. `live_check` (75, console/release) → `target_image_ensure` (84) → `live_check`
8. `engine_preconditions` → `volumes_prepare` → `choose_port` → `print_summary` →
   `volumes_apply` → up/run

### Step 6a — host declaration refusal (FR-009, FR-010)

`hv=${XDG_CONFIG_HOME:-$HOME/.config}/autonomous/targets/$segment/volumes.toml`; when `[ -e "$hv" ] ||
[ -L "$hv" ]`, stderr:

```
autonomous: <hv>: host volume declarations are retired
autonomous:   move its [[volume]] entries into <target>/.autonomous.toml and delete <hv>
autonomous: nothing was started; fix .autonomous.toml and retry
```

exit 2. Shell only (no Python, no docker call). Runs whether or not the target file declares
volumes. Nothing created except the identity container already removed by `--rm`.

### `volumes_prepare` / `volumes_apply`

- `volumes_prepare <image>`: always calls `target_file.py volumes plan --repo "$target" --context
  <ctx> --records` (ctx = `segment`, `uid`, `gid`, `image_env`); empty output ⇒ no records ⇒
  `volumes_apply` is a no-op with zero docker calls and no output (no-volume start argv
  byte-identical to 057).
- `volumes_apply`: unchanged docker calls (`volume create` with the three labels, one
  provisioning container). Overlay path `$state_root/volumes/$segment/applied.compose.json`.
  Summary line `volumes  <target>/.autonomous.toml`.
- Removed: `volumes_declaration_path` and its location guard (FR-013); `capability_vars` in
  `volumes_context` (cross-table checks already ran in step 5).

## `volumes --target <repo> [--init]`

- `--init` (anywhere in argv for `volumes`): exit 2 at option parsing, before `--target` is
  resolved or any image is inspected:
  `autonomous: volumes --init is retired; declare [[volume]] entries in .autonomous.toml`.
- Otherwise: identity as today, then
  `exec python3 target_file.py volumes show --repo "$target" --context <ctx> --present <json>`.
  Never tests for the host file (FR-009a). Usage text drops `[--init]`.

## `reset-cache --target <repo> [--volume <name>]... [--engine]`

Unchanged flow; the selection comes from
`target_file.py volumes select --repo "$target" [--volume n]...`. Empty selection (absent file, no
entries) prints `no declared volumes` as today. Never tests for the host file. Label check before
`docker volume rm` unchanged.

## `stop --target <repo> [--purge]`

Unchanged. Does not read `.autonomous.toml` and does not test for the host file; `--purge` removes
labelled user volumes of the segment by label (041 R12).

## Exit codes

No new code. Host-file refusal and `volumes --init`: 2.
