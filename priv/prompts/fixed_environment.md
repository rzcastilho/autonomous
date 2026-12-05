## Environment

The environment of this session is fixed. It is exactly what the target's `.autonomous.toml`
declares (`image.apt`, `image.setup`, `image.manager`) and the image built from it.

- Do not install system packages or toolchains by hand: no `apt-get`, no `sudo`, no installer
  scripts, no global toolchain installs. This session has no privilege for it, and nothing
  installed here would last.
- If the work cannot proceed because a dependency is missing, stop. Append this section to this
  feature's `spec.md`, one bullet per missing dependency, the name in backticks, then end the
  session:

      ## NEEDS HUMAN

      - `<dependency>` — <what needs it>

- If this feature's `spec.md` already has a `## NEEDS HUMAN` section that lists missing
  dependencies, check each one first. If every one is now present, delete the whole section and
  continue. If any is still missing, leave the section as it is and end the session.
- If your task is to change the environment (a new tool, a version bump, a new system package),
  edit `.autonomous.toml` or the manager file in this branch, never the running container. The
  change takes effect only after the pull request is merged and the container is restarted; this
  session keeps the current environment. Do not stop for a dependency your own task adds.
