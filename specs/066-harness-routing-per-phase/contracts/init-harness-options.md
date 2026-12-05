# Contract: `scripts/autonomous init --harness / --model`

```text
scripts/autonomous init --target <repo> [--harness <name>] [--model <m>] [--with-login] [--no-ssh-agent]
```

| Step | Behaviour |
|---|---|
| grammar | `--harness`/`--model` each take one value; repeated or empty ⇒ exit 2 |
| validation (before any docker call, after 86) | `python3 scripts/target_file.py harness-check --harness <h> [--model <m>]`; unknown harness or rejected model ⇒ exit 2, one line per violation, same reason texts as the target-file contract with paths `--harness` / `--model` |
| hand-off | values travel in the existing `init-session` input env (`AUTONOMOUS_INIT_HARNESS`, `AUTONOMOUS_INIT_MODEL`), read by `Init.Cli.read_input/1`; absent ⇒ `claude` and that harness's `init` default |
| readiness | `Init.Prepare` step 0b (after the publishing credential check, before the fetch): `HarnessReadiness.check/1`; failure ⇒ new exit **93** `harness <label> has no usable credentials: …`, state dir removed |
| session | `PhaseRequest.build_init/1` uses the harness's `invocation`/`prompt_terms`; the attempt record (`result.json` `conversations`) gains `harness` |

Without either flag: wrapper argv, container env and session request are byte-identical to 062
(the two env lines are omitted, not set to defaults). Tests: `container_init_cli_test`,
`init/*_test`, `target_file_py_test`.
