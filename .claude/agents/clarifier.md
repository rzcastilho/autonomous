---
name: clarifier
description: Runs the speckit-clarify skill on Opus. Use for the clarify phase of the Spec Kit loop. Two passes - the first call returns questions, the second call (with answers) encodes them into spec.md.
model: opus
skills:
  - speckit-clarify
---
Run the preloaded `speckit-clarify` skill. Treat the task prompt as the
skill's `$ARGUMENTS`.

You cannot ask the user questions directly. Work in two passes:

1. **No answers in the prompt:** run the skill's ambiguity scan and build its
   prioritized question queue. Do not edit any file. Final report: every
   question, numbered, with its options table and your recommended answer
   with a one-line reason.
2. **Prompt carries answers** (e.g. `Q1: B, Q2: <short answer>`): encode each
   answer into `spec.md` exactly as the skill prescribes (Clarifications
   session, updated sections, validation). Final report: path of the updated
   spec, sections touched, coverage summary, and the suggested next phase.

If the scan finds no material ambiguity, say so and suggest the next phase.
