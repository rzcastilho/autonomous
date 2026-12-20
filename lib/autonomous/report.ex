defmodule Autonomous.Report do
  @moduledoc """
  Render a `Coordinator` snapshot as a plain-text table for the `iex` operator
  surface. Pure — takes the snapshot map, returns a string.
  """

  alias Autonomous.{
    BugfixNote,
    BugfixOutcome,
    Config,
    DeadlineOutcome,
    HarnessNote,
    Pipeline,
    PublishOutcome
  }

  @doc "Format a `Coordinator.status/0` snapshot as a table."
  @spec format_status(map()) :: String.t()
  def format_status(snapshot) do
    rows =
      snapshot
      |> Map.get(:per_feature, %{})
      |> Enum.sort_by(fn {id, _} -> id end)
      |> Enum.map(fn {id, info} ->
        [
          id,
          spec_number(Map.get(info, :spec_number)),
          to_string(info.status),
          elapsed(info.elapsed_ms)
        ]
      end)

    [
      table([["FEATURE", "SPEC", "STATUS", "ELAPSED"] | rows]),
      "",
      "totals: #{format_totals(Map.get(snapshot, :totals, %{}))}",
      "spend:  $#{fmt_spend(Map.get(snapshot, :spend, 0.0))}#{spend_suffix(snapshot)}",
      advanced_line(snapshot),
      harnesses_lines(snapshot),
      bugfix_lines(snapshot),
      awaiting_line(snapshot),
      clarify_line(snapshot),
      stopped_line(snapshot),
      run_state(snapshot)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n")
  end

  # ---- helpers ------------------------------------------------------------

  # `number` (the FEATURE column) and `spec_number` are distinct fields
  # (022) — the wave-local identity and the repo-monotonic spec directory
  # number — rendered under their own labels, "not allocated" before the
  # feature has started (Constitution Principle VII: machine values, no
  # borrowed number).
  defp spec_number(n) when is_integer(n), do: String.pad_leading(Integer.to_string(n), 3, "0")
  defp spec_number(_), do: "not allocated"

  defp elapsed(nil), do: "-"
  defp elapsed(ms) when ms < 1000, do: "#{ms}ms"
  defp elapsed(ms), do: "#{Float.round(ms / 1000, 1)}s"

  defp format_totals(totals) when map_size(totals) == 0, do: "(none)"

  defp format_totals(totals) do
    totals
    |> Enum.sort_by(fn {k, _} -> to_string(k) end)
    |> Enum.map_join("  ", fn {status, n} -> "#{status}=#{n}" end)
  end

  # 065: the share of the spend that is not a reported figure, when there is one. Absent
  # when everything was reported (the pre-065 line, byte for byte).
  defp spend_suffix(snapshot) do
    kinds = Map.get(snapshot, :spend_kinds) || %{}

    parts =
      for {kind, label} <- [estimate: "estimated", tokens: "from tokens"],
          amount = Map.get(kinds, kind, 0),
          amount > 0,
          do: "#{label} $#{fmt_spend(amount * 1.0)}"

    if parts == [], do: "", else: " (#{Enum.join(parts, ", ")})"
  end

  defp fmt_spend(n) when is_float(n), do: :erlang.float_to_binary(n, decimals: 2)
  defp fmt_spend(n), do: to_string(n)

  # Feature 021: absent entirely when no feature advanced under *proceed*, so
  # the :escalate-path report is byte-identical to today's (SC-002).
  defp advanced_line(snapshot) do
    case Map.get(snapshot, :report) do
      %{advanced_with_findings: [_ | _] = ids} ->
        "advanced: #{Enum.join(ids, ", ")}   (proceeded past unresolved findings)"

      _ ->
        nil
    end
  end

  # 066 (FR-010): one `harnesses:` line per feature that ran any attempt on a harness other than
  # the default; absent otherwise, so a Claude-only report is the pre-066 text byte for byte.
  defp harnesses_lines(snapshot) do
    case Map.get(snapshot, :report) do
      %{harnesses: %{} = by_feature} when map_size(by_feature) > 0 ->
        by_feature
        |> Enum.sort_by(fn {id, _} -> id end)
        |> Enum.map_join("\n", fn {id, attempts} ->
          "harnesses: " <> HarnessNote.report_line(id, attempts)
        end)

      _ ->
        nil
    end
  end

  # 070: one `bugfix:` line per bug fix; absent for a spec-driven run.
  defp bugfix_lines(snapshot) do
    case Map.get(snapshot, :report) do
      %{bugfix: %{} = by_feature} when map_size(by_feature) > 0 ->
        by_feature
        |> Enum.sort_by(fn {id, _} -> id end)
        |> Enum.map_join("\n", fn {id, %{attempts: n} = bugfix} ->
          "bugfix: " <>
            BugfixNote.report_line(
              id,
              [%{bugfix_attempt: n}],
              Map.get(bugfix, :outcomes, []),
              Map.get(bugfix, :verify_after_merge)
            )
        end)

      _ ->
        nil
    end
  end

  # FR-017: names the feature that broke the chain and why, when the run
  # parked rather than drained clean.
  defp stopped_line(snapshot) do
    case Map.get(snapshot, :report) do
      %{stopped_by: %{feature_id: id, status: status, reason: reason}} ->
        "stopped: #{id} (#{status}) — #{format_reason(reason)}"

      _ ->
        nil
    end
  end

  # `{:empty_checkpoint, phase}` (net two) reads distinctly from
  # `{:missing_artifact, phase, artifact}` — same phase, different failure:
  # the phase committed no change at all, vs. it wrote something that isn't
  # the named artifact. A publish-failed/branch-drift reason (027) renders via
  # `PublishOutcome.describe/1`. Every other reason renders as before (FR-013).
  #
  # 029: every non-answer exit from `:awaiting_answers` reaches this as a
  # `{:needs_human, sub}` tuple (research.md R5); plain `:needs_human` (mode
  # off, or the pre-029 clarify escalation) is untouched by these clauses and
  # falls through to the catch-all exactly as before (SC-003). Public (not
  # `defp`) so a test can assert every variant directly.
  @doc "Render a terminal/escalation reason as it appears in the status table and reports."
  @spec format_reason(term()) :: String.t()
  def format_reason({:needs_human, :rounds_exhausted}),
    do: "needs human — clarify rounds exhausted"

  def format_reason({:needs_human, :answer_timeout}), do: "needs human — answer timeout"

  def format_reason({:needs_human, :breaker}),
    do: "needs human — breaker tripped while awaiting answers"

  def format_reason({:needs_human, :drained}),
    do: "needs human — drained while awaiting answers"

  def format_reason({:needs_human, :restart}),
    do: "needs human — orchestrator restarted while awaiting answers"

  # 063: a session named what the fixed environment lacks; `[]` when the
  # section held no parseable bullet.
  def format_reason({:needs_human, {:missing_dependencies, [_ | _] = names}}),
    do: "needs human — missing dependencies: " <> Enum.join(names, ", ")

  def format_reason({:needs_human, {:missing_dependencies, []}}),
    do: "needs human — see ## NEEDS HUMAN in spec.md"

  # 067: names that are aliases of a capability the image was built with.
  def format_reason(
        {:needs_human, {:missing_dependencies, names, [declared_capabilities: pairs]}}
      ) do
    declared = Enum.map_join(pairs, ", ", fn {name, cap} -> "#{name} → #{cap}" end)

    format_reason({:needs_human, {:missing_dependencies, names}}) <>
      " (declared capability: #{declared})"
  end

  def format_reason({:empty_checkpoint, phase}), do: "#{phase} committed no change"

  # 032: a session that ended waiting on a command the CLI moved to the background.
  # `where` is the phase atom, or a chunk's task-phase ref.
  def format_reason({:backgrounded_command, where, [cmd | rest]}) do
    "#{background_where(where)} ended waiting on backgrounded command: " <>
      String.slice(cmd, 0, 120) <>
      if(rest == [], do: "", else: " (+#{length(rest)} more)")
  end

  # 034: a harness session that died instead of finishing — carries the CLI's
  # own message. `where` is a phase atom, a chunk's task-phase ref, or
  # `{:remediation, attempt}`.
  def format_reason({:session_died, where, %{kind: kind, excerpt: excerpt}}) do
    "#{died_where(where)} session #{died_phrase(kind)}: #{excerpt}"
  end

  # 036: the CLI ignored the committed pack's permissions because the workspace
  # was untrusted. Historical renderer — 039 never produces this reason (the
  # gate was strict-only); pre-039 records still carry it. `where` as for
  # `:session_died`.
  def format_reason({:untrusted_workspace, where, %{workspace: workspace, kinds: kinds}}) do
    kinds_text = if kinds == [], do: "(unknown)", else: Enum.join(kinds, ", ")

    tail =
      case workspace do
        nil ->
          "session had no working directory"

        path ->
          "workspace #{path} is not trusted (projects[\"#{path}\"].hasTrustDialogAccepted)"
      end

    "untrusted_workspace in #{died_where(where)} — CLI ignored #{kinds_text} " <>
      "from the committed pack; #{tail}. Trust it, then resume/2."
  end

  # 066 (FR-007, FR-008): a routed harness the target or the container cannot serve. Refused at
  # start, before anything is created.
  def format_reason({:harness_integration_missing, harness, dir, hint}),
    do:
      "harness #{harness_label(harness)}: #{dir} missing in the target; install it with: #{hint}"

  def format_reason({:harness_credentials_missing, harness, names}),
    do:
      "harness #{harness_label(harness)}: no usable credentials " <>
        "(set one of #{Enum.join(names_env(names), ", ")}" <>
        "#{login_hint(names)})"

  def format_reason({:harness_not_installed, harness, _why}),
    do: "harness #{harness_label(harness)}: the CLI is not installed or is not compatible"

  def format_reason({:init_harness_unready, problem}),
    do: format_reason(problem) <> "\ninit needs its harness ready; nothing was started"

  # 066: the `harness:` run option names something the catalog or a routed model rule refuses
  # (contracts/target-file-run-harness.md). Same per-key text as the file validator; nothing was
  # created.
  def format_reason({:run_harness_invalid, violations}) do
    lines =
      Enum.map(violations, fn
        {key, _value, :unknown_key} -> "  #{key}: unknown key"
        {key, value, reason} -> "  #{key}: #{inspect(value)} #{reason}"
      end)

    Enum.join(
      ["autonomous: the harness option is invalid; nothing was started"] ++
        lines ++ ["fix the harness option and retry"],
      "\n"
    )
  end

  # 059: the `[run]` snapshot handed to the container carries a value the orchestrator rejects
  # (contracts/run-defaults-json.md Boot). Every violation is listed; boot stops.
  def format_reason({:run_defaults_invalid, violations}) do
    lines =
      Enum.map(violations, fn
        {key, _value, :unknown_key} -> "  #{key}: unknown key"
        {key, value, :malformed} -> "  #{key}: #{inspect(value)} is not a run-defaults document"
        {key, value, reason} -> "  #{key}: #{inspect(value)} #{reason}"
      end)

    Enum.join(
      ["autonomous: the [run] snapshot from .autonomous.toml is invalid; nothing was started"] ++
        lines ++ ["fix .autonomous.toml and restart the container"],
      "\n"
    )
  end

  # 039: a refused start/continue names the retired key and why it is gone
  # (contracts/run-start.md § 1).
  def format_reason({:retired_option, :budget_usd}),
    do: "budget_usd is retired — cost is informational; runs never stop on spend"

  def format_reason({:retired_option, :containment_profile}),
    do:
      "containment_profile is retired — there is one containment behaviour; run in the container"

  # 047: attachment refusals (one line per file) and the post-start failures.
  def format_reason({:attachments, refusals}) when is_list(refusals) do
    Enum.map_join(refusals, "; ", fn %{file: file, reason: reason} ->
      "#{file}: #{attachment_reason(reason)}"
    end)
  end

  def format_reason({:attachments, reason}),
    do: "could not commit the attachments: " <> attachment_commit_reason(reason)

  def format_reason({:attachments_changed, names}) when is_list(names),
    do:
      "attachments changed since the run started: " <>
        Enum.join(names, ", ") <> " (resume with the original files)"

  # 051: start from a GitHub issue. Each refusal names the cause and the remedy.
  def format_reason({:issue, {:malformed, input}}),
    do: "issue #{inspect(input)} is not an issue reference — use 42, #42 or the issue URL"

  def format_reason({:issue, {:pull_request, n}}),
    do: "##{n} is a pull request, not an issue — name an issue with the :issue option"

  def format_reason({:issue, {:other_repository, given, target}}),
    do:
      "issue belongs to #{issue_repo(given)}, not the target #{issue_repo(target)} — " <>
        "use an issue of #{issue_repo(target)}"

  def format_reason({:issue, {:unsupported_remote, url}}),
    do:
      "the pr_remote URL #{inspect(mask_issue(url))} is not a GitHub repository URL — " <>
        "set pr_remote to the GitHub remote"

  def format_reason({:issue, {:not_found, n}}),
    do: "issue ##{n} was not found in the target repository — check the number"

  def format_reason({:issue, {:closed, n}}),
    do: "issue ##{n} is closed — reopen it or pick an open issue"

  def format_reason({:issue, {:unreadable, detail}}),
    do:
      "could not read the issue: #{issue_detail(detail)} — " <>
        "check the gh login (GH_TOKEN or the host gh login) and the network"

  def format_reason({:issue, {:already_started, %{} = info}}) do
    pr = if info[:pr_url], do: " (PR #{info.pr_url})", else: ""

    "issue already started: feature #{info.feature_id} in run #{info.run_id} is " <>
      "#{info.status}#{pr} — continue_run/1 or end_run/1 that run, or merge/close its pull request"
  end

  def format_reason({:issue, {:leftover_worktree, %{} = info}}) do
    "issue has a leftover worktree from feature #{info.feature_id} (run #{info.run_id}, " <>
      "#{info.status}): #{info.path} — a new start would collide with it. Inspect it, then free it " <>
      "with Autonomous.resolve(#{inspect(info.feature_id)}) or " <>
      "`git worktree remove #{info.path}` (and delete its branch to start clean)"
  end

  def format_reason({:issue, other}),
    do: "issue start refused: #{mask_issue(inspect(other))}"

  def format_reason({:preflight, problems}) when is_list(problems),
    do: "preflight failed: " <> Enum.map_join(problems, "; ", &format_reason/1)

  # 070: the bugfix attempt limit is out of range.
  def format_reason({:invalid_bugfix_max_attempts, value}),
    do: "bugfix_max_attempts #{inspect(value)} is not an integer from 1 to 5"

  # 072: the re-fix bound and the verify-after-merge opt-in.
  def format_reason({:invalid_bugfix_max_refixes, value}),
    do: "bugfix_max_refixes #{inspect(value)} is not an integer from 0 to 3"

  def format_reason({:invalid_bugfix_accept_deferred, value}),
    do: "bugfix_accept_deferred #{inspect(value)} is not a boolean"

  # 070: a resume named a phase the feature's workflow does not have. The term carries only
  # the phase, so the workflow it was refused for is the other one.
  def format_reason({:unknown_phase, phase}),
    do: "unknown phase #{inspect(phase)}" <> phase_hint(phase)

  # 048: publishing credentials. The term stays a 3-tuple; the text names the
  # `pr_remote` config key rather than embedding the remote URL.
  def format_reason({:publish_credential_missing, :push, :no_agent}),
    do:
      "push has no credential: no SSH agent forwarded " <>
        "(start an agent and ssh-add a key on the host, or set GH_TOKEN in .env)"

  def format_reason({:publish_credential_missing, :push, :agent_no_keys}),
    do:
      "push has no credential: the SSH agent holds no keys " <>
        "(ssh-add on the host, or set GH_TOKEN in .env)"

  def format_reason({:publish_credential_missing, :push, :agent_unreachable}),
    do:
      "push has no credential: the SSH agent socket is not reachable " <>
        "(restart the container, or set GH_TOKEN in .env)"

  def format_reason({:publish_credential_missing, :push, :https_remote_no_token}),
    do:
      "push has no credential: the pr_remote URL is HTTPS and GH_TOKEN is unset " <>
        "(set GH_TOKEN in .env, or switch the remote to SSH)"

  def format_reason({:publish_credential_missing, :pr, :no_login}),
    do:
      "PR creation has no credential: no gh login " <>
        "(gh auth login on the host, or set GH_TOKEN in .env)"

  def format_reason({:publish_credential_missing, :pr, :keyring_only}),
    do:
      "PR creation has no credential: the host gh login is in the OS keyring " <>
        "(set GH_TOKEN in .env)"

  # Target-pack refusals from earlier releases (the pack marker, its contract
  # and the legacy hook/deny checks are gone). Nothing produces these any more;
  # they render older records.
  def format_reason({:pack_outdated, rel, hint}), do: "#{rel}: #{hint}"
  def format_reason({:pack_local_tracked, rel, hint}), do: "#{rel} is tracked: #{hint}"

  def format_reason({:invalid_settings, rel}),
    do: "#{rel} is not a JSON object — fix or remove it, commit, and re-run"

  def format_reason({:pack_supply, reason}),
    do: "could not supply the target pack: " <> format_reason(reason)

  # 040: why a session's conversation was not (fully) captured. Capture never
  # changes a session's outcome; these only explain the saved record.
  def format_reason({:open_failed, {:bad_identity, field}}),
    do: "capture not started — missing or invalid #{field}"

  def format_reason({:open_failed, posix}),
    do: "could not open the conversation file — #{posix_text(posix)}"

  def format_reason({:write_failed, posix}),
    do: "writing the conversation failed — #{posix_text(posix)}"

  def format_reason({:frame_failed, message}),
    do: "a frame could not be recorded — #{message}"

  def format_reason(:recorder_down), do: "the recorder stopped before the session ended"
  def format_reason(:close_timeout), do: "closing the conversation timed out"

  # 040: a recorded session's outcome (`ConversationOutcome`).
  def format_reason(:completed), do: "completed"
  def format_reason(:deadline_exceeded), do: "deadline exceeded"
  def format_reason(:exhausted), do: "turn budget exhausted"
  def format_reason(:incomplete_session), do: "session ended with work outstanding"

  # 061: `init` preparation failures that are not refusals (the worktree or a state file
  # could not be written). Each ends with the next action.
  def format_reason({:init_worktree_add, output}),
    do:
      "could not create the init worktree: #{output}; " <>
        "nothing was committed; fix the cause and run init again"

  def format_reason({:init_state_write, {path, posix}}),
    do:
      "could not write #{path}: #{posix_text(posix)}; " <>
        "nothing was committed; fix the cause and run init again"

  def format_reason({:init_state_write, reason}),
    do:
      "could not write the init state: #{posix_text(reason)}; " <>
        "nothing was committed; fix the cause and run init again"

  # 061: `init` refusals before any session (contracts/init-session.md). Each ends with the
  # next action; the repository is the instance's target checkout.
  def format_reason({:init_fetch_failed, remote, tail}) do
    secs = max(div(Config.refresh_base_timeout_ms(), 1000), 1)

    "could not fetch #{remote} within #{secs}s: #{tail}; " <>
      "check the remote and its credentials, then run init again"
  end

  def format_reason({:init_base_missing, remote_ref}),
    do:
      "#{remote_ref} does not exist after the fetch; " <>
        "push the base branch or set the PR base, then run init again"

  def format_reason({:init_file_exists, remote_ref}) do
    repo = init_repo()

    "#{remote_ref} already has .autonomous.toml; pull it into #{repo} " <>
      "and start with: scripts/autonomous console --target #{repo}"
  end

  # Feature 062 (contracts/init-preflight.md "Rendered lines"). One line per credential problem
  # (the feature-run wording), then the closing line; multi-line by design.
  def format_reason({:init_publish_credential, problems}) when is_list(problems) do
    Enum.map_join(
      problems,
      "\n",
      &format_reason/1
    ) <> "\ninit needs both credentials to open its pull request; nothing was started"
  end

  def format_reason({:init_pr_open, urls}) when is_list(urls) do
    Enum.map_join(urls, "\n", fn url ->
      "pull request #{url} from autonomous-init is still open; review or close it, then run init again"
    end)
  end

  def format_reason({:init_lookup_failed, remote, :pull_request, tail}),
    do:
      "could not look up pull requests from autonomous-init on #{remote}: #{tail}; " <>
        "check the remote and the gh login, then run init again"

  def format_reason({:init_lookup_failed, remote, :remote_branch, tail}),
    do:
      "could not look up branch autonomous-init on #{remote}: #{tail}; " <>
        "check the remote and its credentials, then run init again"

  def format_reason({:init_leftover, :remote_branch, %{remote: remote, repo: repo, base: base}}),
    do:
      "branch #{remote}/autonomous-init exists with no open pull request; " <>
        "open one with: cd #{repo} && gh pr create --head autonomous-init --base #{base} --fill, " <>
        "or delete it with: git -C #{repo} push #{remote} --delete autonomous-init"

  def format_reason({:init_leftover, kind, name}) when kind in [:branch, :worktree] do
    repo = init_repo()

    "#{kind} #{name} is left from a previous init; review it, or remove it with: " <>
      "git -C #{repo} worktree remove #{leftover_worktree(kind, name)} && " <>
      "git -C #{repo} branch -D autonomous-init"
  end

  def format_reason({:session_died, kind}) when kind in [:start_failed, :ended_early],
    do: "session #{died_phrase(kind)}"

  # 070: the only other refusal of the `workflow:` option.
  def format_reason({:unsupported_option, :workflow}),
    do: "option workflow is only accepted by run_spec (it is read from the run record after that)"

  def format_reason(reason),
    do:
      PublishOutcome.describe(reason) || BugfixOutcome.describe(reason) ||
        DeadlineOutcome.describe(reason) || inspect(reason)

  defp phase_hint(phase) do
    cond do
      Pipeline.phase?(phase, :sdd) -> " for a bug fix" <> phase_list(:bugfix)
      Pipeline.phase?(phase, :bugfix) -> " for a spec-driven feature" <> phase_list(:sdd)
      true -> ""
    end
  end

  defp phase_list(workflow),
    do: " (its phases are #{Enum.join(Pipeline.phases(workflow), ", ")})"

  @doc "Render a recorded session's outcome term (`ConversationOutcome`)."
  @spec format_outcome(term()) :: String.t()
  def format_outcome({:error, reason}), do: "error: " <> format_reason(reason)
  def format_outcome(other), do: format_reason(other)

  defp posix_text(posix) when is_atom(posix), do: posix |> :file.format_error() |> to_string()
  defp posix_text(other), do: inspect(other)

  defp died_where({:remediation, n}), do: "remediation attempt #{n}"
  defp died_where(where), do: background_where(where)

  defp died_phrase(:start_failed), do: "failed to start"
  defp died_phrase(:ended_early), do: "ended without a result"

  defp background_where(%Autonomous.TaskPhaseRef{} = ref),
    do: ~s(task-phase #{ref.number || ref.ordinal} "#{ref.title}")

  defp background_where(where), do: to_string(where)

  defp run_state(%{finished?: true}), do: "state:  finished"
  defp run_state(_), do: "state:  running"

  # 029, contracts/facade-api.md Status, research.md R14: absent entirely when
  # nothing awaits (mode off, or on but nothing waiting), so mode-off output
  # is byte-identical (FR-002). Structurally at most one entry (one-at-a-time
  # run), but this renders any number the same way.
  defp awaiting_line(snapshot) do
    case Map.get(snapshot, :awaiting, %{}) do
      empty when map_size(empty) == 0 ->
        nil

      awaiting ->
        awaiting
        |> Enum.sort_by(fn {id, _} -> id end)
        |> Enum.map_join("\n", &format_awaiting/1)
    end
  end

  defp format_awaiting({id, %{round: round, max_rounds: max_rounds} = info}) do
    "awaiting: #{id} round #{round}/#{max_rounds} waited " <>
      "#{duration(elapsed_seconds(info))} #{duration(remaining_seconds(info))} left"
  end

  defp elapsed_seconds(%{started_at: started_at}),
    do: DateTime.diff(DateTime.utc_now(), started_at)

  defp remaining_seconds(%{deadline_at: deadline_at}),
    do: max(DateTime.diff(deadline_at, DateTime.utc_now()), 0)

  defp duration(seconds) when seconds < 60, do: "#{seconds}s"
  defp duration(seconds), do: "#{div(seconds, 60)}m"

  # 029, data-model.md Coordinator report, research.md R15: absent (not an
  # empty "clarify:" line) whenever no feature ever opened a round — the
  # same byte-identical-when-off discipline as `advanced_line/1`.
  defp clarify_line(snapshot) do
    case Map.get(snapshot, :report) do
      %{clarify_rounds: rounds} when map_size(rounds) > 0 ->
        "clarify: " <>
          (rounds
           |> Enum.sort_by(fn {id, _} -> id end)
           |> Enum.map_join("  ", fn {id, rs} -> "#{id}=#{length(rs)}" end))

      _ ->
        nil
    end
  end

  # Simple monospace table: pad each column to its widest cell.
  defp table(rows) do
    widths =
      rows
      |> Enum.zip()
      |> Enum.map(fn col ->
        col |> Tuple.to_list() |> Enum.map(&String.length/1) |> Enum.max()
      end)

    Enum.map_join(rows, "\n", fn row ->
      row
      |> Enum.zip(widths)
      |> Enum.map_join("  ", fn {cell, w} -> String.pad_trailing(cell, w) end)
    end)
  end

  defp attachment_reason(:not_found), do: "file not found"
  defp attachment_reason(:unreadable), do: "could not be read"
  defp attachment_reason(:empty), do: "file is empty"

  defp attachment_reason(:unsupported_type),
    do: "unsupported file type (PNG, JPEG, GIF, WebP, PDF, .md, .markdown, .txt, .csv, .json)"

  defp attachment_reason(:content_mismatch), do: "content does not match the file extension"
  defp attachment_reason(:corrupt), do: "file is corrupt or truncated"
  defp attachment_reason(:not_text), do: "not valid UTF-8 text"

  defp attachment_reason({:too_large, size, max}),
    do: "#{size} bytes exceeds the per-file limit of #{max} bytes"

  defp attachment_reason({:too_many_files, max}), do: "more than #{max} files (the limit)"

  defp attachment_reason({:total_too_large, total, max}),
    do: "brings the total to #{total} bytes, over the limit of #{max} bytes"

  defp attachment_reason(other), do: "refused (#{format_reason(other)})"

  defp attachment_commit_reason({:write_failed, name, posix}),
    do: "writing #{name} failed (#{posix})"

  defp attachment_commit_reason({:missing_payload, name}), do: "no content for #{name}"
  defp attachment_commit_reason({:git_failed, code, out}), do: "git exited #{code}: #{out}"
  defp attachment_commit_reason(other), do: format_reason(other)

  defp issue_repo(%{host: _, owner: _, repo: _} = r), do: Autonomous.IssueRef.format_repo(r)
  defp issue_repo(other) when is_binary(other), do: other
  defp issue_repo(other), do: inspect(other)

  defp issue_detail(:timeout), do: "timed out"
  defp issue_detail(:busy), do: "another start of this issue is in progress — try again shortly"
  defp issue_detail(:bad_response), do: "unexpected response from GitHub"
  defp issue_detail(:no_default_branch), do: "the repository has no default branch"

  defp issue_detail({:gh_failed, code, excerpt}),
    do: "gh exited #{code}: #{mask_issue(excerpt)}"

  defp issue_detail({:api, messages}) when is_list(messages),
    do: "GitHub said: " <> mask_issue(Enum.join(messages, "; "))

  defp issue_detail({:pr_state, reason}),
    do:
      "could not read the state of the issue's earlier pull request (#{mask_issue(inspect(reason))})"

  defp issue_detail(other), do: mask_issue(inspect(other))

  defp mask_issue(text) when is_binary(text),
    do: Autonomous.CredentialMask.mask(text, Autonomous.CredentialMask.pairs())

  defp init_repo, do: Config.repo() |> Path.expand()

  # The worktree path to remove: the named one, else the init worktree of this instance.
  defp leftover_worktree(:worktree, path), do: path

  defp leftover_worktree(:branch, _) do
    identity = Autonomous.Instance.current()
    Autonomous.Init.Prepare.worktree_path(Config.autonomous_root(), identity.segment)
  end

  # The label a description gives its harness, falling back to the name (a harness that left the
  # catalog since the record was written still renders).
  defp harness_label(name) do
    case Autonomous.HarnessCatalog.fetch(name) do
      {:ok, d} -> d.label
      :error -> name
    end
  end

  # `credentials.env ++ credentials.login_files`: variable names (upper case, no `/` or `.`)
  # first, login files after.
  defp names_env(names), do: Enum.filter(names, &env_name?/1)
  defp env_name?(name), do: name =~ ~r/^[A-Z][A-Z0-9_]*$/

  defp login_hint(names) do
    case Enum.reject(names, &env_name?/1) do
      [] -> ""
      files -> ", or log in: #{Enum.join(files, ", ")}"
    end
  end
end
