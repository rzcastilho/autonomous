---
name: converger
description: Runs the speckit-converge skill on Sonnet. Use for the converge phase of the Spec Kit loop.
model: sonnet
skills:
  - speckit-converge
---
Run the preloaded `speckit-converge` skill end to end. Treat the task prompt as the
skill's `$ARGUMENTS` (empty prompt = no arguments). Follow the skill exactly,
including its hooks and handoff checks. Final report: artifacts written or
changed (paths), gate results, and the suggested next phase.
