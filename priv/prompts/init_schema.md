# `.autonomous.toml` schema (version 1)

TOML. Any key or table not listed here is rejected. Strings are single-line unless stated.

## `version` (required)

The integer `1`.

```toml
version = 1
```

## `[image]`

Declares what the target image adds on top of the orchestrator base image.

- `apt` — list of Debian package names (`name`, `name=version`, `name:arch`); lowercase.
  ```toml
  [image]
  apt = ["libpq-dev", "build-essential"]
  ```
- `setup` — list of single-line shell commands, run in order inside the image build as root.
  Use only when no manager file covers the need.
  ```toml
  setup = ["npm install -g pnpm@9.12.0"]
  ```
- `manager` — array of tables, see below.
- `capabilities` — table, see below.

### `[[image.manager]]`

A toolchain manager whose own files drive the install.

- `name` (required) — lowercase slug, at most 63 characters, unique.
- `install` (required) — list of single-line commands that install the manager itself.
- `run` (required) — list of single-line commands that run the manager against `files`.
- `files` — list of repository-relative paths (normalized POSIX, no `..`) that must exist as
  regular files in the repository; copied into the build and hashed.
- `path` — list of absolute container directories added to `PATH`. Sessions run as an unprivileged user,
  so each directory must be searchable by it: install toolchains under `/opt`, never under `/root`
  (the image build fails with `permissions miss`).
- `env` — table of string variables set in the image. Reserved variables are rejected, among them
  `HOME`, `PATH`, `MISE_YES` and `MISE_TRUSTED_CONFIG_PATHS` (the start sequence sets them);
  `MISE_DATA_DIR` is allowed.

```toml
[[image.manager]]
name = "mise"
install = ["curl -fsSL https://mise.run | MISE_INSTALL_PATH=/opt/mise/bin/mise sh"]
run = ["mise install"]
files = ["mise.toml"]
path = ["/opt/mise/bin", "/opt/mise/shims"]
env = { MISE_DATA_DIR = "/opt/mise" }
```

### `[image.capabilities]`

Switches on orchestrator-owned recipes.

- `web` — `false`, or a table `{ playwright = "MAJOR.MINOR.PATCH" }` (exact version).
- `desktop` — boolean.
- `android` — boolean.
- `docker` — boolean (a rootless container engine for builds and tests that start containers).

```toml
[image.capabilities]
web = { playwright = "1.49.1" }
docker = true
```

## `[[volume]]`

Named Docker volumes that keep toolchains or caches across restarts.

- `name` (required) — lowercase slug, at most 63 characters, unique.
- `path` (required) — absolute container path, not a protected path.
- `env` — table of string variables set for sessions (not reserved variables).
- `path_dirs` — list of directories inside the volume's own `path` added to `PATH`.

```toml
[[volume]]
name = "cargo-cache"
path = "/opt/cargo"
env = { CARGO_HOME = "/opt/cargo" }
path_dirs = ["/opt/cargo/bin"]
```

## `[[registry]]`

A private package registry. Never carries a credential: no token key, no `user@` in `url`.

- `name` (required) — lowercase slug, at most 63 characters, unique.
- `ecosystem` (required) — lowercase slug (for example `npm`, `pypi`, `maven`).
- `url` (required) — absolute `http` or `https` URL with a host.
- `scope` — optional single-line string (for example an npm scope `@acme`).

```toml
[[registry]]
name = "acme-npm"
ecosystem = "npm"
url = "https://npm.acme.example/"
scope = "@acme"
```

## `[run]`

Per-target run defaults. Each sub-table is optional; omit it without evidence.

- `plan_stack` — list of non-blank strings naming the stack the plan phase prefers.
- `models.<phase>` — `"opus"` or `"sonnet"`, for these routed phases only: `specify`, `clarify`,
  `plan`, `tasks`, `analyze`, `implement`, `converge`, `describe`, `assess`, `review`, `fix`,
  `test`.
- `analyze.auto_remediation` — boolean.
- `analyze.auto_remediation_threshold` — one of `low`, `medium`, `high`, `critical`, `blocker`.
- `analyze.auto_remediation_attempt_limit` — integer 1 to 5.
- `analyze.auto_remediation_model` — `"opus"` or `"sonnet"`.
- `analyze.auto_remediation_exhaustion_policy` — `escalate` or `proceed`.
- `clarify.interactive` — boolean.
- `clarify.answer_timeout_s` — integer 60 to 86400.
- `clarify.max_rounds` — integer 1 to 5.
- `limits.phase_timeout_min` — integer >= 1.
- `limits.implement_chunk_timeout_per_task_min` — integer >= 1.
- `bugfix.max_attempts` — integer 1 to 5: how many attempts one bug fix gets.

```toml
[run]
plan_stack = ["Python 3.12", "PostgreSQL"]

[run.models]
implement = "sonnet"

[run.limits]
phase_timeout_min = 45
```
