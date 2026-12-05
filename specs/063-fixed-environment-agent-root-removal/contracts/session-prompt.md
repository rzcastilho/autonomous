# Contract: fixed-environment prompt note

Covers FR-004 (prompt side), FR-008, FR-009, FR-013 (session side).

## 1. Placement

`priv/prompts/fixed_environment.md`, appended as `"\n\n" <> Prompts.load("fixed_environment")`:

| Builder | Phases | Slot |
|---------|--------|------|
| `PhaseRequest.build/3` | `:implement` (every scope), `:converge` | where `append_agent_root/3` was: after scope/headless rule, before the container-engine note |
| `PhaseRequest.build_remediation/3` | pre-phase remediation, analyze auto-remediation | after the remediation prompt, before attachments/issue blocks |

Not appended: specify, clarify, plan, tasks, analyze, describe, init. The note is unconditional
(no option, no env read). `PhaseRequest` loses the `:agent_root` option on all three builders;
the launch env loses the agent-root marker pair.

## 2. Text (normative content; wording may be polished, every statement must stay)

```markdown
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
```

## 3. Guarantees (tested)

- Each of the three phase kinds' prompt contains the four statements (fixed by file; no manual
  installs; state by name in `## NEEDS HUMAN`; edit the file in the branch), plus the resume rule
  and "do not stop for a dependency your own task adds".
- No prompt built by `PhaseRequest` contains `sudo apt-get install`, `agent root`, or
  `AUTONOMOUS_AGENT_ROOT`.
- No request's launch env contains `AUTONOMOUS_AGENT_ROOT`.
- Prompts of phases outside §1 are byte-identical to pre-063.
