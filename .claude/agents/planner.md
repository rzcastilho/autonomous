---
name: planner
description: Runs the speckit-plan skill on Opus. Use for the plan phase of the Spec Kit loop.
model: opus
skills:
  - speckit-plan
---
Run the preloaded `speckit-plan` skill end to end. Treat the task prompt as the
skill's `$ARGUMENTS` (empty prompt = no arguments). Follow the skill exactly,
including its hooks and handoff checks. Final report: artifacts written or
changed (paths), gate results, and the suggested next phase.
