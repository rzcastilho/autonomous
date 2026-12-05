# Contract: wrapper retired flags (064)

Surface: `scripts/autonomous`. Supersedes, for these flags only, feature 031 (`--web`,
`--desktop`, `--android`), 037 (`--apt`), 046 (`--docker`) and the 049/050 exit-79 rule for
build-only options under `--published`.

## Retired flags

| Flag (any form)                 | File key named in the refusal   |
|---------------------------------|---------------------------------|
| `--web`                         | `image.capabilities.web`        |
| `--desktop`                     | `image.capabilities.desktop`    |
| `--android`                     | `image.capabilities.android`    |
| `--docker`                      | `image.capabilities.docker`     |
| `--apt <list>`, `--apt=<list>`  | `image.apt`                     |

"Any form" = the bare flag, `--apt=value`, repeated occurrences. The value of `--apt` is
consumed and never validated; a trailing `--apt` with no value is still refused by name.

## Where the refusal applies

- Commands `build`, `shell`, `console`, `release` (with or without `--published`).
- Every other command keeps its existing handling: `init` → `unknown option` + usage;
  `remote | rpc | port | viewer | stop | volumes | reset-cache` → `unknown option` + usage.
  All exit 2. `test` passes everything to `mix test` (unchanged).

## Order

1. Parse loop (no docker call yet). `--agent-root` (063) still dies at once, exit 2.
2. Each retired flag appends its key to `retired` (argv order, duplicates dropped).
3. An unknown option met while `retired` is non-empty → the retired refusal below, not the
   usage text. An unknown option met while `retired` is empty → today's usage error.
4. After the loop: `retired` non-empty → refusal, exit 2.
5. `build` only: `PLAYWRIGHT_VERSION` non-empty in the environment → refusal, exit 2.
6. Then everything as today (`rpc`/`remote` checks, `--published` block, compose probe, …).

## Messages (stderr, prefix `autonomous: `)

Retired flags, one line:

```
autonomous: retired option(s) <flag>[, <flag>]...: declare <key>[, <key>]... in .autonomous.toml instead; nothing was started
```

Example: `build --web --apt libpq-dev` →
`autonomous: retired option(s) --web, --apt: declare image.capabilities.web, image.apt in .autonomous.toml instead; nothing was started`

Playwright variable (`build` only):

```
autonomous: PLAYWRIGHT_VERSION is retired: declare image.capabilities.web = { playwright = "X.Y.Z" } in .autonomous.toml instead; nothing was built
```

## Exit codes after this slice

| Code | Meaning (changed rows only)                                                     |
|------|---------------------------------------------------------------------------------|
| 2    | usage; also a retired option (063 `--agent-root`, 064 flags, `PLAYWRIGHT_VERSION`) |
| 5    | image not built; engine messages name `image.capabilities.docker`, never `build --docker` |
| 79   | `--published` with a command other than `release` (the build-only-option rule is gone) |

No code is added. Every refusal above happens before the first `docker` invocation: the
`StubDocker` call log is empty.

## Engine sidecar decision

`with_docker` is set only by `capabilities_apply` from the file's `docker = true`. Local start
with a missing `autonomous-engine:local` → `target_image.py engine` builds it (84 on failure).
Published start → pulls `<registry>/autonomous-engine:<ref>` (unchanged). Start without
`docker = true` → no engine overlay, no `engine_preconditions`, argv byte-identical to today's
start without `--docker`.

Exit-5 messages:

- `image autonomous-engine:local not found; declare image.capabilities.docker = true in .autonomous.toml (the start builds it)`
  — reachable only if the on-demand build path is skipped (published reference without the
  engine image is 81 instead); kept as a guard.
- `image <tag> has no docker client; declare image.capabilities.docker = true in .autonomous.toml`

## `build`

`scripts/autonomous build [--release]` → `docker compose -p autonomous-bootstrap -f compose.yaml build dev [release]`.
No environment export of `WITH_*`, `EXTRA_APT_PACKAGES`, `PLAYWRIGHT_VERSION`; no engine
service. Usage line: `build [--release]`.

## Usage text

Removed lines: `--apt`, `--docker`, `--android`, the `--web/--desktop/--android` note under
`build`, "not combinable with --android, --apt" under `--published`. `--viewer` reads
"(needs image.capabilities.desktop = true)". Header comment lines 5–9 and 21–40 follow.
