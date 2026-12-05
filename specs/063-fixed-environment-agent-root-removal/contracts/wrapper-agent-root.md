# Contract: `--agent-root` refusal and image/entrypoint removal

Covers FR-001, FR-002, FR-003, FR-016, FR-017, SC-003, SC-004.

## 1. Wrapper (`scripts/autonomous`)

| Invocation | Exit | Stderr | Side effects |
|------------|------|--------|--------------|
| `build --agent-root` | 2 | message below | none (no docker call) |
| `shell\|console\|release --target R --agent-root` | 2 | message below | none |
| `release --target R --published edge --agent-root` | 2 | message below | none (no pull, no 79) |
| any other command `--agent-root` (incl. `init`, `stop`) | 2 | message below | none |

Message (one line):

```text
autonomous: --agent-root is retired: declare system packages in .autonomous.toml (image.apt) or install steps (image.setup), then restart
```

- Refused inside the option loop, wherever the flag appears, before compose resolution, target
  lookup, target file check, pull, image build or any `docker` call.
- An earlier, different invalid option keeps its own existing error (still exit 2).
- Usage text and header comment lose `--agent-root`; the 049 comment about deferring it to 79 is
  rewritten for `--apt` only.
- `--apt`, `--web`, `--desktop`, `--android`, `--docker` and their deferral/79 behaviour are
  byte-identical (asserted against `StubDocker`).

## 2. Image

- `Dockerfile`: no `WITH_AGENT_ROOT` ARG, no `sudo` install, no `/etc/sudoers.d/autonomous-agent-root`,
  no `/etc/apt/apt.conf.d/99autonomous-no-remove`.
- `compose.yaml`: no `WITH_AGENT_ROOT` build arg (dev and release services).
- `docker-bake.hcl`: comment no longer lists it; `ci_bake_guard_test` still refuses the name.
- `image-runtime-check.sh minimal`: `absent sudo` group unchanged.
- Default suite guard (hermetic, text only): `Dockerfile` and `compose.yaml` contain no
  `WITH_AGENT_ROOT`, `sudoers.d` or `99autonomous-no-remove`.
- `WITH_AGENT_ROOT` in the operator's environment is not refused: the wrapper always overwrote it,
  so it was never an operator surface (spec Assumptions).

## 3. Entrypoint (`scripts/container-entrypoint.sh`)

- No `agent_root()` function; no call in the instance start (old step 4d) or in `init-session`.
- No `agent-root` smoke command; `AUTONOMOUS_AGENT_ROOT` is never exported or unset.
- Every other step's order and output is unchanged.

## 4. Smoke (`scripts/container-smoke.sh sysdeps`)

- Keeps: `--apt` packages installed and recorded, base packages recorded.
- Drops: `sudo -n true`, agent-root advertisement, `sudo apt-get install`, no-remove checks.
- Adds: `command -v sudo` absent in the dev image built by the smoke.
