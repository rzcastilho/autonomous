# Contract: Issue reader boundary (`Autonomous.IssueReader`)

The only module that knows the `gh` / GitHub GraphQL contract for issues.

## `read(target, number) :: {:ok, Issue.t(), default_branch} | {:error, reason}`

`target` = `%{host, owner, repo}` from the `pr_remote` URL.

Invocation (argv, no shell):

```text
gh api graphql --hostname <host> -F owner=<owner> -F name=<repo> -F number=<n> -f query=<Q>
```

- `cd: Config.repo()`, `stderr_to_stdout: true`.
- env: `PullRequest.gh_env(PublishAuth.publish_env())` — the boot-captured login dir / token and the
  non-interactive switches. Nothing else.
- Run under `Task.Supervisor.async_nolink(Autonomous.SessionSup, …)`; on no reply within
  `Config.issue_read_timeout_ms/0`, `Task.shutdown(task, :brutal_kill)` → `{:error, {:unreadable, :timeout}}`.

Query `Q`:

```graphql
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    defaultBranchRef { name }
    issueOrPullRequest(number: $number) {
      __typename
      ... on Issue {
        number title body state url
        labels(first: 100) { nodes { name } }
      }
    }
  }
}
```

No comments, reactions, timeline or assignees are selected (FR-004). No mutation exists in this
module (FR-019).

## Classification (`Issue.classify/2`, pure)

| Payload | Result |
|---|---|
| `__typename: "Issue"`, `state: "OPEN"` | `{:ok, %Issue{}, default_branch}` |
| `__typename: "Issue"`, `state: "CLOSED"` | `{:error, {:closed, n}}` |
| `__typename: "PullRequest"` | `{:error, {:pull_request, n}}` |
| `issueOrPullRequest: null` (with or without `NOT_FOUND` error) | `{:error, {:not_found, n}}` |
| `repository: null` / other `errors` | `{:error, {:unreadable, {:api, messages}}}` |
| undecodable JSON | `{:error, {:unreadable, :bad_response}}` |
| `gh` exit ≠ 0 | `{:error, {:unreadable, {:gh_failed, code, masked_excerpt}}}` |
| `defaultBranchRef: null` (empty repository) | `{:error, {:unreadable, :no_default_branch}}` |

`masked_excerpt`: first 500 bytes of output after `CredentialMask`.

## `pr_state(pr_url) :: {:ok, :open | :closed | :merged} | {:error, reason}`

`gh pr view <pr_url> --json state` with the same env and timeout. `OPEN|CLOSED|MERGED` mapped to
atoms; anything else `{:error, {:unexpected_state, s}}`.

## Fixtures

`test/fixtures/issue/*.json`: open, closed, pull_request, not_found, repo_not_found, empty_body,
large_body, labels, no_default_branch. The default suite uses fixtures only; one
`@moduletag :integration` test reads a real issue.
