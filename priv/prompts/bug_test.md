This is the `test` step of a bug fix. Run the command above.

- The slug is given: read `{{REPORT_DIR}}/assessment.md` and `{{REPORT_DIR}}/fix.md`, and write
  `{{REPORT_DIR}}/test.md`. This session is headless: you are in the command's automated mode,
  and there is nobody to ask.
- Do not modify source code or tests.
- You may run the project's own test suite, however long it takes. Destructive or
  network-dependent checks stay out.
- `Result` is exactly one of `verified`, `partial` or `failed`.
- The `## Checks Performed` table must have rows whose `Check` cell is `Reproduction (post-fix)`,
  `New / updated tests` and `Regression suite`, and whose `Result` cell is exactly one of `pass`,
  `fail`, `skipped` or `not-run`. Report what you actually ran: a `verified` result without a
  `pass` in all three counts as unverified.
