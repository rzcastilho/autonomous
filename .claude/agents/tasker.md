---
name: tasker
description: Runs the speckit-tasks skill on Sonnet. Use for the tasks phase of the Spec Kit loop.
model: sonnet
skills:
  - speckit-tasks
---
Run the preloaded `speckit-tasks` skill end to end. Treat the task prompt as the
skill's `$ARGUMENTS` (empty prompt = no arguments). Follow the skill exactly,
including its hooks and handoff checks. Final report: artifacts written or
changed (paths), gate results, and the suggested next phase.
