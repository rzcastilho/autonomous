# Contract: `.autonomous.toml` version 1 and `target_file.py check`

## File

Location: the root of the `--target` working tree. Encoding: UTF-8 TOML 1.0.

```toml
version = 1

[image]
apt = ["libpq-dev", "pkg-config"]
setup = ["corepack enable"]

[[image.manager]]
name = "mise"
install = ["curl -fsSL https://mise.run | sh"]
run = ["mise install"]
files = ["mise.toml"]
path = ["/home/autonomous/.local/share/mise/shims"]
env = { MISE_EXPERIMENTAL = "1" }
```

A file holding only `version = 1` is valid. Field rules: [data-model.md](../data-model.md).

## Command

```text
python3 scripts/target_file.py check --repo <absolute target path>
```

Reads `<repo>/.autonomous.toml`. Writes nothing to disk. Prints only to stderr.

| Result | Exit | stderr |
|---|---|---|
| valid, all files match `HEAD` | 0 | empty |
| valid, n files differ | 0 | n warning lines |
| any violation | 2 | violation block, no warnings |
| Python < 3.11 | 2 | `autonomous: .autonomous.toml needs python3 >= 3.11 (tomllib); found X.Y.Z` |

The command is not called when the file is absent (the wrapper exits 83 first).

## Warning line

```text
autonomous: warning: <relative path> differs from its committed version; using the working tree
```

`<relative path>` is `.autonomous.toml` or a manager `files` entry as written.

## Violation block

```text
autonomous: <repo>/.autonomous.toml: 3 problems
autonomous:   capabilities: unknown table
autonomous:   token: unknown key
autonomous:   image.manager[1].files[1]: ../x is outside the repository
autonomous: nothing was started; fix .autonomous.toml and retry
```

- One line per distinct (key, cause), in file order.
- A parse error has no key: `autonomous:   not valid TOML: <tomllib message>`;
  empty file: `autonomous:   file is empty`. No other check runs after a parse
  error.
- A file that is a directory, unreadable, not UTF-8, a symlink resolving
  outside the repo, or a symlink that does not resolve (dangling) yields one
  keyless line naming the cause (`does not resolve` for a dangling symlink).
- The value of an unknown key is never printed.
