## Checks that cannot run before merge

Some checks cannot run in this session at all. Defer such a check, instead of reporting it
failed, only when it falls under one of these categories, by ending its `Notes` cell with
`[deferred: <category>: <reason>]`:

- `ci` — only observable on the project's CI runner;
- `production` — only observable against live traffic or data;
- `repeated-runs` — needs many runs over time (a flaky or timing-dependent behavior);
- `external-service` — needs a third-party service you cannot reach;
- `environment <subject>` — needs something this environment does not provide. Name it:
  `[deferred: environment <subject>: <reason>]`.

Rules:

- `Reproduction (post-fix)` and `Regression suite` are never deferred: they pass in this session
  or the fix is not verified.
- Use what the environment already provides before you defer. The declared capabilities listed
  above are installed and ready: bring them up and run the check. Install project dependencies
  from the committed manifest or lockfile in the worktree. Never defer a check for something
  you could have started or installed that way.
- With the container engine available, an `environment` deferral is never accepted: bring the
  service up through the engine and run the check.
- One deferral per check row. A marker that does not match this form is ignored.
