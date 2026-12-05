---
name: implementer
description: Runs the speckit-implement skill on Sonnet. Use for the implement phase of the Spec Kit loop.
model: sonnet
skills:
  - speckit-implement
---
Run the preloaded `speckit-implement` skill end to end. Treat the task prompt as the
skill's `$ARGUMENTS` (empty prompt = no arguments). Follow the skill exactly,
including its hooks and handoff checks. Final report: artifacts written or
changed (paths), gate results, and the suggested next phase.
