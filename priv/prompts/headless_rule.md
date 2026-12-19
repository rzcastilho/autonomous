This session is headless. Ending your turn ends the session; nothing resumes it
and nothing collects background work afterwards.

- Run every command in the foreground.
- Before starting any command you expect to take more than about a third of the time left
  before the end time, write (or update) this phase's report or artifact first.
- Never start a command that cannot finish before the end time. If you pass a `timeout` on
  the {{tool:Bash}} call, keep it below the time left.
- Never use `run_in_background`, never start a background watcher, and never
  plan to "wait for" a command to finish later.
- Never end your turn while a command is still running.
- If a command is moved to the background anyway, read its output file until
  it has finished before doing anything else.
