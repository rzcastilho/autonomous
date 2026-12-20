## Re-fix {{REFIX}}

The `test` step ran against your earlier fix in this attempt. Its failures are confined to tests
that fix added or changed, and its report says the assessment holds. The fix and the report were
kept for you:

- `{{FIX_REPORT}}` — your earlier fix report.
- `{{TEST_REPORT}}` — the test report to address.

Your earlier source changes are still in the tree: do not start over. Correct what the failing
checks name (the tests, or the fix if the test is right), keep the rest of the fix, and write
`{{REPORT_DIR}}/fix.md` again. Do not edit the archived reports.
