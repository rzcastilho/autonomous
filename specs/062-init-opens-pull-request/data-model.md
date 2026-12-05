# Data model: Init opens a pull request

No Mnesia change (schema stays v11); `init` never opens the store. Everything below is a file in the
run's state directory `<state_root>/init/<segment>/<stamp>/` (0700, files 0600), extending spec 061's
data model.

## SessionRecord (`attempt-<n>.session.json`) — extended

| Field | Type | Change |
|-------|------|--------|
| `version`, `attempt`, `status`, `reason`, `conversations`, `capture`, `cost_usd`, `cost_source`, `model` | — | unchanged (061) |
| `closing` | string \| null | **new**. `PhaseResult.final_text` of the attempt's last session, masked with `CredentialMask.mask(_, CredentialMask.pairs())` in the session container. `null` when the session produced no text. Additive; `version` stays 1 and readers ignore unknown keys. |

## PullRequestBody (`pr-body.md`) — new

Written by `target_init.py body` on the host after the commit; rewritten masked by the publish container
before `gh` (atomic replace, 0600). Shape (contracts/init-pr-body.md):

1. Fixed intro: what `.autonomous.toml` is.
2. One part per **declared section**, fixed order, each with a fixed heading:

   | Key (closing heading) | Declared when | Body heading |
   |-----------------------|---------------|--------------|
   | `image.manager` | `[[image.manager]]` has ≥ 1 entry | Managers |
   | `image.apt` | `[image] apt` non-empty | System packages |
   | `image.capabilities` | any capability on | Capabilities |
   | `image.setup` | `[image] setup` non-empty | Setup steps |
   | `volume` | `[[volume]]` has ≥ 1 entry | Volumes |
   | `registry` | `[[registry]]` has ≥ 1 entry | Registries |
   | `run` | `[run]` non-empty | Run defaults |

   Content: the closing message's text under `## <key>`, verbatim; `no rationale given` when the heading is
   absent or empty. Managers also get one fixed line `- <name>: no rationale given` per declared manager
   whose `name` starts no line under `## image.manager` (FR-004). Registries also get a fixed list: `name`,
   `ecosystem`, variable name.
3. Proof: the target image tag from check 3.
4. Fixed outro: the file takes effect when it is in the operator's checkout and the container is started
   again.

When cut (R8): the sentence `Some sections were cut to fit the pull request size limit.` follows the intro,
and each cut section ends with `(cut at <n> lines; full text in <conversation path>)`.

Rules: ≤ 60,000 bytes UTF-8; no build output; no token value (masked twice: capture, publish).

## PublishRecord (`publish.json`) — new

Written by `Init.Publish.run/1` (container).

| Field | Type | Meaning |
|-------|------|---------|
| `version` | 1 | |
| `status` | `"published"` \| `"push_failed"` \| `"pr_failed"` | outcome |
| `branch` | string | `autonomous-init` |
| `remote` | string | push remote (`Config.pr_remote/0`) |
| `base` | string | pull-request base (`Config.pr_base/0`) |
| `pushed` | boolean | the push completed |
| `url` | string \| null | pull request URL when `published` |
| `failure` | string \| null | `PublishOutcome.describe/1` text when failed (output already masked) |

Transitions: `push_failed` ⇐ push non-zero (`pushed: false`, no `gh` call); `pr_failed` ⇐ push ok, `gh`
non-zero (`pushed: true`); `published` ⇐ both ok.

## InitResult (`result.json`) — extended

| Field | Change |
|-------|--------|
| `outcome` | gains `"published"` and `"publish_failed"`, which replace `"committed"` as the end of a run whose checks passed (an interrupt after the commit is `publish_failed`, `reason: "interrupted"`); `"failed"` unchanged |
| `pr_url` | **new**, string \| null |
| `pushed` | **new**, boolean \| null (null when no publish ran) |
| `worktree_removed` | **new**, boolean \| null (true on success, false when removal failed, null otherwise) |
| others | unchanged; `version` stays 1 (additive) |

## Refusal reasons (Elixir terms, rendered by `Report.format_reason/1`)

| Term | Exit | Source |
|------|-----:|--------|
| `{:init_publish_credential, [PublishAuth.problem()]}` | 90 | `Init.Prepare` step 0 |
| `{:init_pr_open, [url]}` | 92 | step 3 |
| `{:init_lookup_failed, remote, :pull_request \| :remote_branch, tail}` | 88 | steps 3, 4 |
| `{:init_leftover, :remote_branch, %{ref: "<remote>/autonomous-init", remote: remote, repo: repo, base: base}}` | 87 | step 4 (map carries what the rendered line names) |
| `{:publish_failed, :push_failed \| :pr_failed, detail}` | 91 | `Init.Publish` (existing term and wording) |

## Lifecycle of the dedicated branch and worktree

| State | Local branch | Remote branch | Worktree | Open PR | Re-run |
|-------|--------------|---------------|----------|---------|--------|
| success | kept | pushed | removed | yes | 92 |
| push failed | kept | absent | kept | no | 87 (local) |
| PR failed | kept | pushed | kept | no | 87 (remote, names `gh pr create`) |
| PR closed unmerged | kept or deleted | kept or deleted | — | no | 87 while either branch exists |
| PR merged, pulled into base | any | any | — | no | 86 |
