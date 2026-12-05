# Contract: pull request body and the closing message

## Prompt change (`priv/prompts/init.md`, section "Closing message")

Replaces 061's text. The agent ends with one `## <key>` heading per section the file declares, keys exactly:
`image.manager`, `image.apt`, `image.capabilities`, `image.setup`, `volume`, `registry`, `run`. Under
`## image.manager`, one line per manager starting with its `name`. Under every heading, the repository files
(and lines where useful) that justify each entry. No heading for a section the file does not declare. No
`## version`. `init_schema.md` and its parity test are unchanged.

## `target_init.py body --state <dir> --tag <tag>`

Wrapper step 15a, after a successful commit (step 14), before the publish container. Hardened git env.

Inputs: `prepare.json` (worktree, repo), the committed `.autonomous.toml` read from the worktree with
`tomllib` (the same bytes check 2 validated), the `closing` field of the last `attempt-<n>.session.json`
(the committed attempt), the conversation paths of that attempt, `--tag`.

Output: `pr-body.md` (0600, atomic). Exit 0; 2 on unreadable inputs (the wrapper then treats it as a
publish failure, exit 91, with the reason printed — the commit is kept; no `pr-body.md` and no
`publish.json` exist, so the hand-publish lines use `--fill`, contracts/init-publish.md).

### Body (Markdown, in this order)

```
## What this is

`.autonomous.toml` tells the autonomous orchestrator how to build the container image its sessions run
in for this repository, and the run defaults for this target. An agent wrote it with
`scripts/autonomous init`; the orchestrator validated it and built the target image from it.

## Managers                       ← only for declared sections, fixed order (data-model.md)
<closing text under "## image.manager", verbatim, or: no rationale given>

## System packages
…
## Registries
<closing text, or: no rationale given>

| name | ecosystem | token variable |
|------|-----------|----------------|
| <name> | <ecosystem> | `AUTONOMOUS_REGISTRY_TOKEN_<NAME>` |

## Proof

Target image built from this file: `<tag>`.

## When it takes effect

The file takes effect once it is in the operator's checkout (merge this pull request and pull) and the
orchestrator container is started again (`scripts/autonomous console --target <repo>`).
```

When no section is declared (a file with only `version = 1`), the sections part is one line:
`The file declares no image or run settings: the repository gave no evidence for any.`

### Rules

- Heading match is exact on the trimmed heading text; text runs to the next `## ` line or the end.
- Text under a heading for an undeclared section is dropped; nothing is added that the agent did not write
  (FR-005).
- Per manager (FR-004): a declared `[[image.manager]]` `name` counts as covered when some line under
  `## image.manager`, after trimming and stripping a leading `- ` or `* ` list marker and backticks, starts
  with that name followed by end of line or a non-name character (`:`, space, `—`, `-`, `(`). For each
  declared manager not covered, `body` appends the fixed line `- <name>: no rationale given` at the end of
  the Managers section (after the agent's text, or in place of a lone `no rationale given` when the heading
  is absent or empty). It never writes rationale.
- Size: ≤ 60,000 bytes UTF-8. Over it, cut the longest section at a line boundary (repeat) and end it with
  `(cut at <n> lines; full text in <conversation path>)`; add `Some sections were cut to fit the pull
  request size limit.` after the intro.
- No build output, no log excerpt; the only check-3 datum is the tag string.

## Masking

Twice, with the same function the recorder uses (`CredentialMask.mask(_, CredentialMask.pairs())`):
at capture (`closing`, session container) and on the whole body (publish container, before `gh`).
