This is the `fix` step of a bug fix. Run the command above.

- The slug is given: read `{{REPORT_DIR}}/assessment.md` and `{{REPORT_DIR}}/review.md`, and
  write `{{REPORT_DIR}}/fix.md`. This session is headless: you are in the command's automated
  mode, and there is nobody to ask.
- The assessment passed review. Proceed also when its verdict is
  `likely valid, needs reproduction`.
- Never edit `assessment.md` or `review.md`.
- `Status` is exactly one of `applied`, `partial` or `not-applied`.
- If you find the assessment was wrong, stop changing code, say what you found under
  `## Deviations from Assessment`, and recommend re-running the assessment there. Leave that
  section empty when the fix did not depart from the assessment.
