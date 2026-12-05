# Data model: Target image build

No store change (schema stays v10). Every entity below lives on the host, as a Docker
image, an image label, or a file under the state root, or in the session launch env.

## Image inputs

| Field | Source | Notes |
|---|---|---|
| `generator` | constant `G` in `scripts/target_image.py` | Raised when the generated Dockerfile shape changes |
| `base` | `docker image inspect -f '{{.Id}}' <base ref>` | `sha256:…` image ID |
| `image` | parsed `[image]` table of `.autonomous.toml`, `{}` when absent | Canonical JSON: sorted table keys, arrays in order |
| `files` | `[[manager name, rel path, sha256(bytes)], …]` | Manager order, then `files` order. Bytes as written |

Rules:
- The inputs are computed only after `target_file.py check` passes, so every `files`
  entry exists and stays inside the repository.
- Nothing outside these four fields affects the hash (FR-004).

## Image tag

`autonomous-target-<repo-segment>:<hash16>`

- `<hash16>`: the first 16 hex characters of `sha256(canonical JSON of the inputs)`.
- `<repo-segment>`: the instance segment, lowercased, with any character outside
  `[a-z0-9._-]` replaced by `-`. The exact segment is kept in a label, and every
  filter uses that label.

## Target image labels

| Label | Value |
|---|---|
| `dev.autonomous.kind` | `target-image` |
| `dev.autonomous.segment` | the exact instance segment |
| `dev.autonomous.target.base` | the base image ID |
| `dev.autonomous.target.packages` | sha256 of canonical JSON of `image.apt` (`[]` when absent) |
| `dev.autonomous.target.managers` | sha256 of canonical JSON of `image.manager` plus `files` digests |
| `dev.autonomous.target.setup` | sha256 of canonical JSON of `image.setup` (`[]` when absent) |

The base's own labels (`dev.autonomous.uid|gid|identity`) are inherited unchanged.

**What changed** (FR-015), compared with the segment's most recently created other target image:

| Label differs | Printed category |
|---|---|
| `target.base` | `base` |
| `target.packages` | `packages` |
| `target.managers` | `manager files` (manager entries or file contents) |
| `target.setup` | `setup` |
| none, hash differs | `image recipe` |
| no previous image | `first image of this segment` |

## Build step

One unit that can fail and is named in output.

| Kind | Label (printed and named on failure) |
|---|---|
| system packages | `packages: <pkg> <pkg> …` |
| manager command | `<manager>: <command>` (each `install`, then each `run`) |
| setup command | `setup: <command>` |
| permissions | `permissions` |
| permissions check | `permissions: <path entry>: <file>` (failure detail) |
| agent CLI check | `agent CLI check` |

`COPY`, `ENV`, `WORKDIR`, `USER` and `LABEL` are not printed as steps. The generator
writes a step table (BuildKit ordinal → label) next to the Dockerfile.

## Build state (per segment, host)

Directory: `$HOME/.autonomous/target-images/<segment>/`

| File | Lifetime | Content |
|---|---|---|
| `build.lock` | permanent, empty | `flock` target, held for tag check + build + cleanup |
| `build.log` | replaced by each build of the segment | full `docker build --progress=plain` output; no credential |

The build context is a temporary directory that is removed in all cases, success,
failure or interrupt.

## Target image lifecycle

```text
(absent) --ensure, tag missing--> building --success--> present (tagged, labelled)
building --failure/interrupt--> (absent)        # docker tags only on success
present --ensure, same tag--> present           # "reused"
present --later successful build, no container uses it--> removed
present --stop --purge--> removed
```

## Session PATH prefix

Read from the VM's OS environment when a request is built.

| Variable | Set by | Content |
|---|---|---|
| `AUTONOMOUS_VOLUME_PATH` | volumes overlay (feature 041) | colon-joined declared volume `path_dirs` |
| `AUTONOMOUS_TARGET_PATH` | target image `ENV` | colon-joined manager `path` entries, file order |
| `PATH` | inherited | as the VM sees it (erts/bin first in the release shape) |

`SessionPath.prefixed/1`: both prefixes empty → `nil` (no `PATH` key in the launch env).
Otherwise volume dirs ++ target dirs ++ inherited dirs, first occurrence kept, empty
entries dropped.
