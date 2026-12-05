# Contract: environment-change note in the pull request body

Covers FR-014, SC-005.

## 1. Inputs (facade `pr_text/2`)

- `changed = Worktree.changed_paths(Config.repo(), wt.branch, base)` — new; runs
  `git -C <repo> diff --name-only <base>...<branch>`; `{:ok, [path]}` | `{:error, reason}`.
  `{:error, _}` → warning logged, `changed = []`.
- `declared = DeclaredEnvironment.current()` — `{:ok, %DeclaredEnvironment{}}` | `{:error, _}`.

Neither reads any file in a worktree. Nothing under `lib/` reads `.autonomous.toml`.

## 2. Decision — `EnvironmentChange.pr_note(changed, declared)` (pure)

```
watched = [".autonomous.toml"] ++ (for {:ok, d} <- [declared], m <- d.managers, f <- m.files, do: f)
hits    = changed ∩ watched   (both sides with a leading "./" stripped; order of `changed`)
hits == [] → ""
else       → note(hits)
```

## 3. Text

```text


**Environment change.** This pull request changes `<p1>`, `<p2>`. The change takes effect after
this pull request is merged and the container is restarted (`scripts/autonomous stop`, then
start again); runs before that keep the current environment.
```

(Two leading newlines, like every other note.)

## 4. Composition

`PrText.build/3` context gains `:environment_note` (string, default `""`). Order of notes:
`Remediation.pr_note` · `Attachments.pr_note` · **environment note** · `Issue.pr_note`. Applies to
the described body and the fallback body alike.

## 5. Cases

| Changed paths | Declared managers' files | Note |
|---------------|--------------------------|------|
| `mise.toml`, `lib/a.ex` | `["mise.toml"]` | yes, names `mise.toml` |
| `.autonomous.toml` | `{:error, _}` | yes |
| `mise.toml` | `{:error, _}` | no |
| `lib/a.ex` | `["mise.toml"]` | no |
| `./mise.toml` | `["mise.toml"]` | yes |
| `{:error, _}` from git | any | no (warning logged) |
