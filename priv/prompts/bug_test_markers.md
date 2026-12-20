## Test report markers

Two additions to `{{REPORT_DIR}}/test.md`, read by the orchestrator exactly as written:

- Add a bullet `- **Reassess**: no` or `- **Reassess**: yes` next to `Result`. Say `no` only when
  the assessment still holds and the fix is right as far as you can tell; say `yes` when the
  evidence points at a wrong assessment or a wrong approach. Leave it out when you are not sure.
- When a check in `## Checks Performed` is a test the fix itself added or changed (the fix report
  lists it) and that test is what fails, end its `Notes` cell with `[fix-test: <path>]`, the path
  of that test file relative to the repository root. Repeat the marker for each file. Never put
  the marker on a check whose failure is in code outside what the fix added or changed.
