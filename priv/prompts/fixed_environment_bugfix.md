## Environment

The environment of this session is fixed: the system packages, toolchains and declared capabilities
that the target's `.autonomous.toml` declares (`image.apt`, `image.setup`, `image.manager`,
`image.capabilities`) and the image built from it.

- Do not install system packages or toolchains by hand: no `apt-get`, no `sudo`, no installer
  scripts, no global toolchain installs. This session has no privilege for it, and nothing
  installed here would last.
- The project's own dependencies are not the environment. A fresh worktree has none installed
  (`node_modules`, `deps`, a virtualenv, vendored packages): install them into the worktree from the
  project's committed manifest and lockfile with the project's package manager. That is ordinary
  build work, never a missing dependency. If your task needs a new project package, add it to the
  manifest and lockfile and commit both in this branch; do not install a project package that is not
  recorded there.
- If a project install fails because a system library or toolchain is absent, the missing dependency
  is that system library or toolchain: name it, not the project package.
- Before you conclude a tool is missing, look where the image puts it (see Capabilities, when
  present), not only at the tool's default location.
- If the work cannot proceed because a dependency is missing, stop. Append this section to
  `{{NEEDS_HUMAN_FILE}}` (create the file if it does not exist), one bullet per missing
  dependency, the name in backticks, then end the session:

      ## NEEDS HUMAN

      - `<dependency>` — <what needs it>

- If `{{NEEDS_HUMAN_FILE}}` already has a `## NEEDS HUMAN` section that lists missing
  dependencies, check each one first, at the location the image advertises for it. If every one is
  now present, delete the whole section and continue. If any is still missing, leave the section as
  it is and end the session.
- If your task is to change the environment (a new tool, a version bump, a new system package, a
  capability), edit `.autonomous.toml` or the manager file in this branch, never the running
  container. The change takes effect only after the pull request is merged and the container is
  restarted; this session keeps the current environment.
  Do not stop for a dependency your own task adds.
