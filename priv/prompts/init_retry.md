# Retry: the previous attempt did not pass a check

Your previous attempt at this task failed the check quoted at the end of this
message. The quoted text is the check's own output, unedited.

The repository state you start from is whatever the previous attempt left. Put it
back in order first:

- The branch `autonomous-init` must end at commit `{{FORK}}` with only
  `.autonomous.toml` changed. Revert every other path to its state at
  `{{FORK}}` and delete any other file you created.
- If a commit was made on top of `{{FORK}}`, undo it with
  `git reset --mixed {{FORK}}` (keep the working tree), then revert any path
  other than `.autonomous.toml`.
- If the branch was switched or `HEAD` is detached, switch back to
  `autonomous-init`.

Then fix `.autonomous.toml` so the failed check passes. Change only what the
check's output points at, and keep state-only-what-the-repository-states: do not
invent a value to make a check pass. Do not commit, do not switch branch, do not
push.

End the session again with the closing message described above: one
`## <section>` per table you wrote (and one for `version`), each naming the
repository files that justify its values.

The failed check's output:

{{FEEDBACK}}
