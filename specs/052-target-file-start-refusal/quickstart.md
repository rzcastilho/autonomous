# Quickstart: validate feature 052

Contracts: [target-file-format.md](contracts/target-file-format.md),
[wrapper-cli.md](contracts/wrapper-cli.md).

## Automated (hermetic)

```bash
mise exec -- mix test test/autonomous/target_file_py_test.exs \
  test/autonomous/container_target_file_cli_test.exs \
  test/autonomous/target_file_apt_grammar_test.exs
mise exec -- mix test   # full suite: existing wrapper CLI tests still pass
```

Expected: all green. The CLI test asserts the stub `docker` log holds no
`pull`, `run`, `create` or `up` call after a 83 or 2 refusal.

## By hand

Prerequisites: `scripts/autonomous build`, Python ≥ 3.11 on the host.

```bash
t=$(mktemp -d)/demo && mkdir -p "$t" && git -C "$t" init -q -b main \
  && git -C "$t" commit -q --allow-empty -m init

# US1: missing file → 83, nothing created
scripts/autonomous release --target "$t"; echo "exit=$?"        # exit=83, names scripts/autonomous init
docker ps -a --filter label=com.docker.compose.project | wc -l   # unchanged count

# US3: three violations in one report → 2
printf 'version = 1\ntoken = "x"\n[capabilities]\n[[image.manager]]\nname="m"\ninstall=[]\nrun=[]\nfiles=["../x"]\n' > "$t/.autonomous.toml"
scripts/autonomous console --target "$t"; echo "exit=$?"         # 3 problems listed, exit=2; "x" not printed

# US2 + US4: valid, uncommitted → one warning, start proceeds
printf 'version = 1\n' > "$t/.autonomous.toml"
scripts/autonomous console --target "$t"                         # warning for .autonomous.toml, console ready
scripts/autonomous stop --target "$t"
git -C "$t" add .autonomous.toml && git -C "$t" commit -qm target
scripts/autonomous console --target "$t"                         # no warning
scripts/autonomous stop --target "$t"

# FR-018: other commands ignore the file
rm "$t/.autonomous.toml"; scripts/autonomous port --target "$t"; echo "exit=$?"   # same as before (1: no running instance)

# Ordering: option error wins
scripts/autonomous release --target "$t" --published edge --apt x; echo "exit=$?"  # exit=79
```

Smoke: `scripts/container-smoke.sh us1` etc. keep passing (their targets now
carry a committed `version = 1` file).

## Review

- `.specify/memory/constitution.md`: version 9.0.0, Sync Impact Report on top,
  Principle III states the three limits (SC-007).
- `CLAUDE.md`, `docs/container.md`, `docs/runbook.md`, `docs/enforcement.md` no
  longer say the orchestrator reads no configuration from a target.
