You are writing the first `.autonomous.toml` for this repository. It declares how the
orchestrator builds the container image that later sessions run in, and per-target run
defaults. You are in a dedicated git worktree of the repository, at its root.

## Task

Write exactly one file: `.autonomous.toml` at the root of the current directory. Change
nothing else. Do not commit, do not switch or create branches, do not push. A human reviews
the result.

## What to read first

Read the repository before writing anything. Look for:

- toolchain manager files: `mise.toml`, `.tool-versions`, asdf, nvm (`.nvmrc`), `pyproject.toml`,
  `go.mod`, `Gemfile`, `rust-toolchain.toml`, `package.json` engines, and similar;
- CI workflows (`.github/workflows/`, other CI config): they show the system packages, setup
  steps and tool versions the project already depends on;
- compose files, container recipes (`Dockerfile`) and dependency manifests;
- documentation (`README`, `CONTRIBUTING`, `docs/`).

## Rules

1. State only what the repository states. Take every exact version from a repository file,
   never from a guess or from memory.
2. Prefer a manager's own files (`[[image.manager]]` with `files = [...]`) over `[image] setup`
   steps. Only list a file in `files` after confirming it exists in this worktree.
3. Leave a key out when the repository gives no evidence for it. A minimal file containing only
   `version = 1` is valid and is the right answer for a repository with no evidence.
4. Never write a credential, token or secret into the file. A private package registry is
   declared with `[[registry]]` and no token; its token comes from the operator's environment.
5. Follow the schema below exactly. A key the schema does not list is rejected.

## Closing message

End the session with a closing message. A human reads it in the pull request that proposes the file.
Write one `## <key>` heading for each section the file declares, with the key spelled exactly as in
this list: `image.manager`, `image.apt`, `image.capabilities`, `image.setup`, `volume`, `registry`,
`run`. Under `## image.manager`, write one line per manager and start each line with the manager's
`name`. Under every heading, name the repository files (and the lines, where useful) that justify each
entry. Write no heading for a section the file does not declare. Do not write a `## version` heading.
