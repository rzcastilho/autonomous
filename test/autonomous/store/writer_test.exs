defmodule Autonomous.Store.WriterTest do
  use Autonomous.StoreCase, async: false

  @repo "o:writer-test"

  defp features(ids) do
    Enum.map(ids, fn id ->
      %{
        feature_id: id,
        slug: "feature-#{id}",
        path: "specs/#{id}",
        number: String.to_integer(id),
        group: :backlog,
        created_at: nil
      }
    end)
  end

  defp open(repo \\ @repo, feature_ids \\ ["001"]) do
    {:ok, run_id} =
      Writer.open_run(repo, %{
        features: features(feature_ids),
        settings: %{max_concurrency: 2},
        scope: :ad_hoc,
        layout: %{}
      })

    {repo, run_id}
  end

  defp read_run(run_key) do
    {:ok, [tuple]} = Mnesia.transaction(fn -> Mnesia.read(:speckit_run, run_key) end)
    {:ok, run} = Records.decode(:speckit_run, tuple)
    run
  end

  defp read_feature(feature_key) do
    {:ok, [tuple]} = Mnesia.transaction(fn -> Mnesia.read(:speckit_feature_run, feature_key) end)
    {:ok, feature} = Records.decode(:speckit_feature_run, tuple)
    feature
  end

  describe "open_run/2" do
    test "writes the run, run_settings, and every feature_run row in one transaction" do
      {repo, run_id} = open(@repo, ["001", "002"])
      run_key = {repo, run_id}

      run = read_run(run_key)
      assert run.state == :in_flight
      assert run.repo_id == repo

      {:ok, [settings_tuple]} =
        Mnesia.transaction(fn -> Mnesia.read(:speckit_run_settings, run_key) end)

      assert {:ok, %Records.RunSettings{settings: %{max_concurrency: 2}}} =
               Records.decode(:speckit_run_settings, settings_tuple)

      assert read_feature({repo, run_id, "001"}).status == :pending
      assert read_feature({repo, run_id, "002"}).status == :pending
    end

    test "run_id is a stable, zero-padded, per-repository sequence" do
      {_repo, run_id_1} = open("o:writer-seq", ["001"])
      {_repo, run_id_2} = open("o:writer-seq", ["001"])

      assert run_id_1 == "r000001"
      assert run_id_2 == "r000002"
    end

    test "starting a new run supersedes the prior in-flight run and its non-terminal features" do
      {repo, run_id_1} = open("o:writer-supersede", ["001", "002"])

      Writer.record_feature_terminal({repo, run_id_1}, "001", :done, nil)

      {_repo, run_id_2} = open("o:writer-supersede", ["003"])

      prior = read_run({repo, run_id_1})
      assert prior.state == :superseded
      assert prior.superseded_by == run_id_2

      # already-:done feature is untouched by the supersession
      assert read_feature({repo, run_id_1, "001"}).status == :done
      # the still-:pending feature is marked ended_by_supersession
      assert read_feature({repo, run_id_1, "002"}).status == :ended_by_supersession
    end

    test "a run counter that fell behind never reuses an existing run's id" do
      {repo, first} = open(@repo, ["001", "002"])
      :ok = Writer.close_run({repo, first}, :all_done)
      before = read_run({repo, first})

      # What a lost counter write leaves after a restart: the run, but the old counter.
      {:ok, :ok} = Mnesia.transaction(fn -> Mnesia.write({:speckit_seq, repo, 1, nil, nil}) end)

      {^repo, second} = open(repo, ["001"])

      assert Ids.run_seq(second) == Ids.run_seq(first) + 1
      assert read_run({repo, first}) == before
      assert read_feature({repo, first, "002"}).slug == "feature-002"

      {:ok, [{:speckit_seq, ^repo, next, _, _}]} =
        Mnesia.transaction(fn -> Mnesia.read(:speckit_seq, repo) end)

      assert next == Ids.run_seq(second) + 1
    end

    test "N concurrent open_run/2 calls for the same repo leave exactly one :in_flight row (FR-034, SC-012)" do
      repo = "o:writer-concurrent-open"

      1..12
      |> Task.async_stream(fn _ -> open(repo, ["001"]) end, max_concurrency: 12)
      |> Stream.run()

      {:ok, rows} = Mnesia.transaction(fn -> Mnesia.index_read(:speckit_run, repo, :repo_id) end)
      in_flight = Enum.filter(rows, fn tuple -> elem(tuple, 4) == :in_flight end)

      assert length(rows) == 12
      assert length(in_flight) == 1
    end
  end

  describe "record_phase_attempt/2" do
    test "writes attempt + cost_entry + checkpoint + transcript in one transaction" do
      {repo, run_id} = open()
      run_key = {repo, run_id}

      assert :ok =
               Writer.record_phase_attempt(run_key, %{
                 attempt: %{
                   feature_id: "001",
                   phase: :specify,
                   ordinal: 1,
                   step: 1,
                   label: "specify",
                   started_at: DateTime.utc_now(),
                   ended_at: DateTime.utc_now(),
                   duration_ms: 100,
                   outcome: :ok,
                   model: "sonnet",
                   cost_usd: 0.2,
                   cost_kind: :actual
                 },
                 cost: %{amount_usd: 0.2, kind: :actual},
                 checkpoint: %{
                   phase: :clarify,
                   last_completed_phase: :specify,
                   status: :in_progress
                 },
                 transcript: "specify output"
               })

      attempt_id = {repo, run_id, "001", :specify, 1}

      {:ok, attempt_rows} =
        Mnesia.transaction(fn -> Mnesia.read(:speckit_phase_attempt, attempt_id) end)

      assert length(attempt_rows) == 1

      {:ok, cost_rows} =
        Mnesia.transaction(fn -> Mnesia.read(:speckit_cost_entry, attempt_id) end)

      assert length(cost_rows) == 1

      {:ok, checkpoint_rows} =
        Mnesia.transaction(fn -> Mnesia.read(:speckit_checkpoint, {repo, run_id, "001"}) end)

      assert length(checkpoint_rows) == 1

      {:ok, transcript_rows} =
        Mnesia.transaction(fn -> Mnesia.read(:speckit_transcript, attempt_id) end)

      assert [{:speckit_transcript, ^attempt_id, "specify output", 14, _}] = transcript_rows
    end

    test "omitting cost/checkpoint/transcript writes only the phase_attempt row" do
      {repo, run_id} = open()
      run_key = {repo, run_id}

      :ok =
        Writer.record_phase_attempt(run_key, %{
          attempt: %{
            feature_id: "001",
            phase: :specify,
            ordinal: 1,
            step: 1,
            label: "specify",
            started_at: DateTime.utc_now(),
            ended_at: DateTime.utc_now(),
            duration_ms: 100,
            outcome: :ok,
            model: "sonnet",
            cost_usd: 0.0,
            cost_kind: :estimate
          }
        })

      attempt_id = {repo, run_id, "001", :specify, 1}

      {:ok, cost_rows} =
        Mnesia.transaction(fn -> Mnesia.read(:speckit_cost_entry, attempt_id) end)

      {:ok, checkpoint_rows} =
        Mnesia.transaction(fn -> Mnesia.read(:speckit_checkpoint, {repo, run_id, "001"}) end)

      {:ok, transcript_rows} =
        Mnesia.transaction(fn -> Mnesia.read(:speckit_transcript, attempt_id) end)

      assert cost_rows == []
      assert checkpoint_rows == []
      assert transcript_rows == []
    end

    test "a checkpoint write supersedes the feature's prior checkpoint in place" do
      {repo, run_id} = open()
      run_key = {repo, run_id}
      feature_key = {repo, run_id, "001"}

      base_attempt = %{
        feature_id: "001",
        step: 1,
        label: "x",
        started_at: DateTime.utc_now(),
        ended_at: DateTime.utc_now(),
        duration_ms: 1,
        outcome: :ok,
        model: "sonnet",
        cost_usd: 0.0,
        cost_kind: :estimate
      }

      Writer.record_phase_attempt(run_key, %{
        attempt: Map.merge(base_attempt, %{phase: :specify, ordinal: 1}),
        checkpoint: %{phase: :clarify, last_completed_phase: :specify, status: :in_progress}
      })

      Writer.record_phase_attempt(run_key, %{
        attempt: Map.merge(base_attempt, %{phase: :clarify, ordinal: 1}),
        checkpoint: %{phase: :plan, last_completed_phase: :clarify, status: :in_progress}
      })

      {:ok, [tuple]} = Mnesia.transaction(fn -> Mnesia.read(:speckit_checkpoint, feature_key) end)
      {:ok, checkpoint} = Records.decode(:speckit_checkpoint, tuple)
      assert checkpoint.phase == :plan
      assert checkpoint.last_completed_phase == :clarify
    end

    # 025 (contracts/implement-chunk-checkpoint-write.md §3): `implement_chunk`
    # is an existing checkpoint column with no writer change of its own — this
    # proves the column round-trips a `ChunkRunner.chunk_checkpoint/4`-shaped
    # map through the same transaction untouched.
    test "implement_chunk round-trips through the checkpoint write" do
      {repo, run_id} = open()
      run_key = {repo, run_id}
      feature_key = {repo, run_id, "001"}

      base_attempt = %{
        feature_id: "001",
        phase: :implement_chunk,
        ordinal: 3,
        step: 6,
        label: "chunk 3/5 Widgets",
        started_at: DateTime.utc_now(),
        ended_at: DateTime.utc_now(),
        duration_ms: 100,
        outcome: :ok,
        model: "sonnet",
        cost_usd: 0.1,
        cost_kind: :actual
      }

      :ok =
        Writer.record_phase_attempt(run_key, %{
          attempt: base_attempt,
          checkpoint: %{
            phase: :implement,
            last_completed_phase: :analyze,
            status: :in_progress,
            reason: nil,
            session_id: "s1",
            analyze_remediation: %{attempts_used: 1, limit: 2},
            implement_chunk: %{
              ordinal: 3,
              number: "3",
              title: "Widgets",
              total: 5,
              sessions_used: 3,
              ceiling: 14,
              scope: :task_phase
            }
          }
        })

      {:ok, [tuple]} = Mnesia.transaction(fn -> Mnesia.read(:speckit_checkpoint, feature_key) end)
      {:ok, checkpoint} = Records.decode(:speckit_checkpoint, tuple)

      assert checkpoint.phase == :implement
      assert checkpoint.last_completed_phase == :analyze
      assert checkpoint.analyze_remediation == %{attempts_used: 1, limit: 2}

      assert checkpoint.implement_chunk == %{
               ordinal: 3,
               number: "3",
               title: "Widgets",
               total: 5,
               sessions_used: 3,
               ceiling: 14,
               scope: :task_phase
             }
    end

    # Feature 021, contracts/advanced-record.md §2.3.
    test "advanced_with_findings lands in the same transaction as the analyze phase attempt" do
      {repo, run_id} = open()
      run_key = {repo, run_id}
      feature_key = {repo, run_id, "001"}

      record = %{
        policy: "proceed",
        attempts_used: 2,
        attempt_limit: 2,
        threshold: "high",
        max_severity: "high",
        findings: [%{"severity" => "high", "title" => "gap"}],
        advanced_at: DateTime.utc_now()
      }

      assert :ok =
               Writer.record_phase_attempt(run_key, %{
                 attempt: %{
                   feature_id: "001",
                   phase: :analyze,
                   ordinal: 1,
                   step: 5,
                   label: "analyze",
                   started_at: DateTime.utc_now(),
                   ended_at: DateTime.utc_now(),
                   duration_ms: 1,
                   outcome: :ok,
                   model: "sonnet",
                   cost_usd: 0.0,
                   cost_kind: :estimate
                 },
                 advanced_with_findings: record
               })

      assert read_feature(feature_key).advanced_with_findings == record
    end

    test "an absent/nil advanced_with_findings leaves the feature-run row untouched" do
      {repo, run_id} = open()
      run_key = {repo, run_id}
      feature_key = {repo, run_id, "001"}

      :ok =
        Writer.record_phase_attempt(run_key, %{
          attempt: %{
            feature_id: "001",
            phase: :analyze,
            ordinal: 1,
            step: 5,
            label: "analyze",
            started_at: DateTime.utc_now(),
            ended_at: DateTime.utc_now(),
            duration_ms: 1,
            outcome: :ok,
            model: "sonnet",
            cost_usd: 0.0,
            cost_kind: :estimate
          }
        })

      assert read_feature(feature_key).advanced_with_findings == nil
    end

    test "parallel writers to disjoint feature keys lose no update (FR-007, SC-008)" do
      feature_ids = for n <- 1..20, do: String.pad_leading(Integer.to_string(n), 3, "0")
      {repo, run_id} = open(@repo, feature_ids)
      run_key = {repo, run_id}

      feature_ids
      |> Task.async_stream(
        fn feature_id ->
          Writer.record_phase_attempt(run_key, %{
            attempt: %{
              feature_id: feature_id,
              phase: :specify,
              ordinal: 1,
              step: 1,
              label: "specify",
              started_at: DateTime.utc_now(),
              ended_at: DateTime.utc_now(),
              duration_ms: 1,
              outcome: :ok,
              model: "sonnet",
              cost_usd: 0.0,
              cost_kind: :estimate
            }
          })
        end,
        max_concurrency: 20
      )
      |> Enum.each(fn {:ok, :ok} -> :ok end)

      {:ok, rows} =
        Mnesia.transaction(fn -> Mnesia.index_read(:speckit_phase_attempt, run_key, :run_key) end)

      assert length(rows) == 20
    end
  end

  describe "conversations (040)" do
    @tag :tmp_dir
    test "refs persist on the attempt (default [] when omitted); prune removes their files after commit",
         %{tmp_dir: root} do
      {:ok, run_id} =
        Writer.open_run("o:writer-conv", %{
          features: features(["001"]),
          settings: %{},
          scope: :ad_hoc,
          layout: %{transcript_root: root}
        })

      run_key = {"o:writer-conv", run_id}
      rel = "conversations/#{run_id}/001/c-1.jsonl"
      file = Path.join(root, rel)
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, "x")

      ref = %Records.ConversationRef{
        conversation_id: "c-1",
        path: rel,
        status: :captured,
        entries: 1,
        bytes: 1,
        outcome: :completed
      }

      attempt = fn phase, extra ->
        Map.merge(
          %{
            feature_id: "001",
            phase: phase,
            ordinal: 1,
            step: 1,
            label: Atom.to_string(phase),
            started_at: DateTime.utc_now(),
            ended_at: DateTime.utc_now(),
            duration_ms: 1,
            outcome: :ok,
            model: "m",
            cost_usd: 0.0,
            cost_kind: :actual
          },
          extra
        )
      end

      :ok =
        Writer.record_phase_attempt(run_key, %{
          attempt: attempt.(:specify, %{conversations: [ref]})
        })

      :ok = Writer.record_phase_attempt(run_key, %{attempt: attempt.(:plan, %{})})

      read = fn phase ->
        {:ok, [t]} =
          Mnesia.transaction(fn ->
            Mnesia.read(:speckit_phase_attempt, {"o:writer-conv", run_id, "001", phase, 1})
          end)

        {:ok, a} = Records.decode(:speckit_phase_attempt, t)
        a
      end

      assert read.(:specify).conversations == [ref]
      assert read.(:plan).conversations == []

      assert File.exists?(file)
      assert :ok = Writer.prune_run(run_key)
      refute File.exists?(file)
    end
  end

  describe "record_remediation_attempt/2" do
    test "writes the corrective phase_attempt, remediation_attempt, cost_entry, and transcript" do
      {repo, run_id} = open()
      run_key = {repo, run_id}

      :ok =
        Writer.record_remediation_attempt(run_key, %{
          remediation: %{
            feature_id: "001",
            ordinal: 1,
            findings: [%{severity: :high}],
            max_severity: :high,
            outcome: :ok,
            cost_usd: 0.3,
            attempt_limit: 2,
            threshold: :high,
            model: "opus"
          },
          phase_attempt: %{
            step: 3,
            label: "remediation",
            started_at: DateTime.utc_now(),
            ended_at: DateTime.utc_now(),
            duration_ms: 100,
            outcome: :ok,
            model: "opus",
            cost_usd: 0.3,
            cost_kind: :actual
          },
          cost: %{amount_usd: 0.3, kind: :actual},
          transcript: "remediation output"
        })

      attempt_id = {repo, run_id, "001", :auto_remediation, 1}

      {:ok, [pa]} = Mnesia.transaction(fn -> Mnesia.read(:speckit_phase_attempt, attempt_id) end)

      assert {:ok, %Records.PhaseAttempt{phase: :auto_remediation}} =
               Records.decode(:speckit_phase_attempt, pa)

      {:ok, [ra]} =
        Mnesia.transaction(fn ->
          Mnesia.read(:speckit_remediation_attempt, {repo, run_id, "001", 1})
        end)

      assert {:ok, %Records.RemediationAttempt{attempt_id: ^attempt_id}} =
               Records.decode(:speckit_remediation_attempt, ra)

      {:ok, [_cost]} = Mnesia.transaction(fn -> Mnesia.read(:speckit_cost_entry, attempt_id) end)

      {:ok, [_transcript]} =
        Mnesia.transaction(fn -> Mnesia.read(:speckit_transcript, attempt_id) end)
    end
  end

  describe "record_feature_started/2" do
    test "flips :pending -> :running and stamps started_at" do
      {repo, run_id} = open()
      feature_key = {repo, run_id, "001"}

      assert read_feature(feature_key).status == :pending
      assert read_feature(feature_key).started_at == nil

      assert :ok = Writer.record_feature_started({repo, run_id}, "001")

      feature = read_feature(feature_key)
      assert feature.status == :running
      assert %DateTime{} = feature.started_at
      assert feature.ended_at == nil
    end

    # The stale-status bug this exists to fix: a resumed feature is running
    # again, and every store-backed reader must see that rather than the
    # divert it is being resumed from.
    test "a resumed feature loses its previous terminal status and reason" do
      {repo, run_id} = open()
      run_key = {repo, run_id}
      feature_key = {repo, run_id, "001"}

      :ok = Writer.record_feature_started(run_key, "001")
      first_start = read_feature(feature_key).started_at

      :ok =
        Writer.record_feature_terminal(
          run_key,
          "001",
          :escalated,
          {:high_findings, :auto_remediation_exhausted}
        )

      assert :ok = Writer.record_feature_started(run_key, "001")

      feature = read_feature(feature_key)
      assert feature.status == :running
      assert feature.terminal_reason == nil
      assert feature.ended_at == nil
      # First start wins — a resume continues the feature, it does not restart
      # its clock.
      assert feature.started_at == first_start
    end

    test "pr_description/pr_url survive a restart" do
      {repo, run_id} = open()
      run_key = {repo, run_id}
      pr = %{pr_title: "Add x", pr_body: "## Summary\n- x"}

      :ok = Writer.record_feature_terminal(run_key, "001", :done, nil, pr_description: pr)
      :ok = Writer.record_pr_url(run_key, "001", "https://example.test/pr/1")

      assert :ok = Writer.record_feature_started(run_key, "001")

      feature = read_feature({repo, run_id, "001"})
      assert feature.pr_description == pr
      assert feature.pr_url == "https://example.test/pr/1"
    end

    test "an unknown feature is an error, never a fabricated row" do
      {repo, run_id} = open()

      assert {:error, {:absent, {^repo, ^run_id, "404"}}} =
               Writer.record_feature_started({repo, run_id}, "404")
    end
  end

  describe "record_feature_terminal/4" do
    test "updates status/terminal_reason/ended_at and deletes the checkpoint on :done" do
      {repo, run_id} = open()
      run_key = {repo, run_id}
      feature_key = {repo, run_id, "001"}

      Writer.record_phase_attempt(run_key, %{
        attempt: %{
          feature_id: "001",
          phase: :specify,
          ordinal: 1,
          step: 1,
          label: "specify",
          started_at: DateTime.utc_now(),
          ended_at: DateTime.utc_now(),
          duration_ms: 1,
          outcome: :ok,
          model: "sonnet",
          cost_usd: 0.0,
          cost_kind: :estimate
        },
        checkpoint: %{phase: :converge, last_completed_phase: :implement, status: :in_progress}
      })

      assert :ok = Writer.record_feature_terminal(run_key, "001", :done, nil)

      feature = read_feature(feature_key)
      assert feature.status == :done
      assert feature.ended_at != nil

      {:ok, checkpoint_rows} =
        Mnesia.transaction(fn -> Mnesia.read(:speckit_checkpoint, feature_key) end)

      assert checkpoint_rows == []
    end

    test "opts[:pr_description] is written in the same transaction (018, FR-037 — replaces Describe.write_pr/3)" do
      {repo, run_id} = open()
      run_key = {repo, run_id}
      feature_key = {repo, run_id, "001"}

      pr = %{pr_title: "Add x", pr_body: "## Summary\n- x"}
      assert :ok = Writer.record_feature_terminal(run_key, "001", :done, nil, pr_description: pr)

      assert read_feature(feature_key).pr_description == pr
    end

    test "pr_url is left alone — the PR is opened after the feature is already :done" do
      {repo, run_id} = open()
      run_key = {repo, run_id}

      assert :ok = Writer.record_feature_terminal(run_key, "001", :done, nil)
      assert read_feature({repo, run_id, "001"}).pr_url == nil
    end

    test "a non-:done terminal leaves the checkpoint in place" do
      {repo, run_id} = open()
      run_key = {repo, run_id}
      feature_key = {repo, run_id, "001"}

      Writer.record_phase_attempt(run_key, %{
        attempt: %{
          feature_id: "001",
          phase: :analyze,
          ordinal: 1,
          step: 1,
          label: "analyze",
          started_at: DateTime.utc_now(),
          ended_at: DateTime.utc_now(),
          duration_ms: 1,
          outcome: :ok,
          model: "opus",
          cost_usd: 0.0,
          cost_kind: :estimate
        },
        checkpoint: %{phase: :analyze, last_completed_phase: :tasks, status: :escalated}
      })

      Writer.record_feature_terminal(run_key, "001", :escalated, "High finding")

      {:ok, checkpoint_rows} =
        Mnesia.transaction(fn -> Mnesia.read(:speckit_checkpoint, feature_key) end)

      assert length(checkpoint_rows) == 1
    end

    test "an unknown feature aborts the transaction and reports to Store.Health" do
      {repo, run_id} = open()
      refute Health.failed?()

      assert {:error, {:absent, _}} =
               Writer.record_feature_terminal({repo, run_id}, "nope", :done, nil)

      assert Health.failed?()
      assert {:failed, {:absent, _}, %DateTime{}} = Health.status()
      # Store.Health is a single named process shared by the whole test run,
      # not reset by StoreCase's per-test setup after THIS test — a poisoned
      # flag left here would fail every later run/1 call anywhere in the
      # suite (mirrors persistence_failure_test.exs's own safeguard).
      Health.clear()
    end
  end

  describe "record_pr_url/3" do
    test "records the URL against an already-terminal feature without touching its status" do
      {repo, run_id} = open()
      run_key = {repo, run_id}
      url = "https://github.com/acme/ledgerlite/pull/12"

      assert :ok = Writer.record_feature_terminal(run_key, "001", :done, nil)
      assert :ok = Writer.record_pr_url(run_key, "001", url)

      feature = read_feature({repo, run_id, "001"})
      assert feature.pr_url == url
      assert feature.status == :done
    end

    test "a later publish for the same feature overwrites the recorded URL" do
      {repo, run_id} = open()
      run_key = {repo, run_id}

      assert :ok = Writer.record_pr_url(run_key, "001", "https://example.test/pull/1")
      assert :ok = Writer.record_pr_url(run_key, "001", "https://example.test/pull/2")

      assert read_feature({repo, run_id, "001"}).pr_url == "https://example.test/pull/2"
    end

    test "an unknown feature aborts the transaction" do
      {repo, run_id} = open()
      refute Health.failed?()

      assert {:error, {:absent, _}} =
               Writer.record_pr_url({repo, run_id}, "nope", "https://example.test/pull/1")

      assert Health.failed?()
      Health.clear()
    end
  end

  describe "record_spec_number/3" do
    test "writes once against an unallocated feature" do
      {repo, run_id} = open()
      run_key = {repo, run_id}

      assert :ok = Writer.record_spec_number(run_key, "001", 15)
      assert read_feature({repo, run_id, "001"}).spec_number == 15
    end

    test "reuse on resume needs no existence check — a second write for the same value is a no-op path callers never take, but the read side (Store.spec_number/2) just returns what was recorded" do
      {repo, run_id} = open()
      run_key = {repo, run_id}

      assert :ok = Writer.record_spec_number(run_key, "001", 3)
      assert Store.spec_number(run_key, "001") == 3
    end

    test "a second allocation for the same feature aborts {:already_allocated, feature_id, n}" do
      {repo, run_id} = open()
      run_key = {repo, run_id}

      assert :ok = Writer.record_spec_number(run_key, "001", 3)

      assert {:error, {:already_allocated, "001", 3}} =
               Writer.record_spec_number(run_key, "001", 4)

      # The original allocation is untouched.
      assert read_feature({repo, run_id, "001"}).spec_number == 3
    end

    test "an unknown feature aborts the transaction" do
      {repo, run_id} = open()
      refute Health.failed?()

      assert {:error, {:absent, _}} = Writer.record_spec_number({repo, run_id}, "nope", 1)

      assert Health.failed?()
      Health.clear()
    end
  end

  describe "record_escalation/2 + resolve_escalation/2" do
    test "escalations for the same feature get sequential ordinals" do
      {repo, run_id} = open()
      run_key = {repo, run_id}

      escalation = %{
        feature_id: "001",
        kind: :escalated,
        phase: :analyze,
        reason: "r1",
        evidence: %{}
      }

      :ok = Writer.record_escalation(run_key, escalation)
      :ok = Writer.record_escalation(run_key, Map.put(escalation, :reason, "r2"))

      {:ok, rows} =
        Mnesia.transaction(fn -> Mnesia.index_read(:speckit_escalation, run_key, :run_key) end)

      assert length(rows) == 2

      ordinals = Enum.map(rows, &elem(&1, 1)) |> Enum.map(&elem(&1, 3)) |> Enum.sort()
      assert ordinals == [1, 2]
    end

    test "resolving sets resolution and never deletes the row" do
      {repo, run_id} = open()
      run_key = {repo, run_id}

      :ok =
        Writer.record_escalation(run_key, %{
          feature_id: "001",
          kind: :escalated,
          phase: :analyze,
          reason: "r1",
          evidence: %{}
        })

      escalation_id = {repo, run_id, "001", 1}

      assert :ok =
               Writer.resolve_escalation(escalation_id, %{
                 resolved_at: DateTime.utc_now(),
                 note: "fixed"
               })

      {:ok, [tuple]} =
        Mnesia.transaction(fn -> Mnesia.read(:speckit_escalation, escalation_id) end)

      {:ok, escalation} = Records.decode(:speckit_escalation, tuple)
      assert escalation.resolution.note == "fixed"
    end

    test "resolving an unknown escalation aborts and reports to Store.Health" do
      assert {:error, {:absent, _}} = Writer.resolve_escalation({"x", "r000001", "001", 1}, %{})
      assert Health.failed?()
      # See the note in the test above — clean up the shared Health process.
      Health.clear()
    end
  end

  describe "record_settings_amendment/3" do
    test "amendments for the same run get sequential ordinals" do
      {repo, run_id} = open()
      run_key = {repo, run_id}

      :ok =
        Writer.record_settings_amendment(
          run_key,
          %{max_concurrency: [2, 3]},
          {repo, run_id, "001", :analyze, 1}
        )

      :ok = Writer.record_settings_amendment(run_key, %{budget_usd: [25.0, 40.0]}, nil)

      {:ok, rows} =
        Mnesia.transaction(fn ->
          Mnesia.index_read(:speckit_settings_amendment, run_key, :run_key)
        end)

      assert length(rows) == 2
    end
  end

  describe "close_run/3" do
    test "sets state completed, outcome, ended_at, and duration_ms" do
      {repo, run_id} = open()
      run_key = {repo, run_id}

      assert :ok = Writer.close_run(run_key, :all_done, spend_usd: 3.5)

      run = read_run(run_key)
      assert run.state == :completed
      assert run.outcome == :all_done
      assert run.outcome_index == :all_done
      assert run.spend_usd == 3.5
      assert run.ended_at != nil
      assert is_integer(run.duration_ms)
    end
  end

  describe "flag_record_incomplete/2" do
    test "sets record_complete? false and the halt_reason, leaving state untouched" do
      {repo, run_id} = open()
      run_key = {repo, run_id}

      assert :ok = Writer.flag_record_incomplete(run_key, {:persistence_failed, :write_timeout})

      run = read_run(run_key)
      assert run.record_complete? == false
      assert run.halt_reason == {:persistence_failed, :write_timeout}
      assert run.state == :in_flight
    end
  end

  describe "park_run/2" do
    test "flips :in_flight -> :parked and records stopped_by/stopped_reason" do
      {repo, run_id} = open("o:writer-park", ["001", "002"])
      run_key = {repo, run_id}

      assert :ok =
               Writer.park_run(run_key, %{
                 stopped_by: "002",
                 status: :halted,
                 reason: "breaker tripped"
               })

      run = read_run(run_key)
      assert run.state == :parked
      assert run.stopped_by == "002"
      assert run.stopped_reason == "breaker tripped"
    end

    test "parking a run that is not :in_flight is refused" do
      {repo, run_id} = open("o:writer-park-notinflight")
      run_key = {repo, run_id}

      :ok = Writer.park_run(run_key, %{stopped_by: "001", status: :failed, reason: "r"})

      assert {:error, :not_in_flight} =
               Writer.park_run(run_key, %{stopped_by: "001", status: :failed, reason: "r2"})

      Health.clear()
    end

    test "an absent run is refused" do
      assert {:error, {:absent, _}} =
               Writer.park_run({"o:writer-park-absent", "r000001"}, %{
                 stopped_by: "001",
                 status: :failed,
                 reason: "r"
               })

      Health.clear()
    end
  end

  describe "continue_run/1" do
    test "flips :parked -> :in_flight and clears stopped_by/stopped_reason, same run_id" do
      {repo, run_id} = open("o:writer-continue")
      run_key = {repo, run_id}

      :ok = Writer.park_run(run_key, %{stopped_by: "001", status: :failed, reason: "r"})
      assert :ok = Writer.continue_run(run_key)

      run = read_run(run_key)
      assert run.state == :in_flight
      assert run.stopped_by == nil
      assert run.stopped_reason == nil
      assert run.run_id == run_id
    end

    test "continuing a run that is not parked is refused" do
      {repo, run_id} = open("o:writer-continue-notparked")
      run_key = {repo, run_id}

      assert {:error, :not_parked} = Writer.continue_run(run_key)
      Health.clear()
    end
  end

  describe "repark_run/2 (035)" do
    test "flips :in_flight -> :parked and restores stopped_by/stopped_reason" do
      {repo, run_id} = open("o:writer-repark")
      run_key = {repo, run_id}

      :ok = Writer.park_run(run_key, %{stopped_by: "001", status: :failed, reason: "r"})
      :ok = Writer.continue_run(run_key)

      assert :ok = Writer.repark_run(run_key, %{stopped_by: "001", stopped_reason: "r"})

      run = read_run(run_key)
      assert run.state == :parked
      assert run.stopped_by == "001"
      assert run.stopped_reason == "r"
    end

    test "a run that is not :in_flight is refused (never re-parks a parked or completed run)" do
      {repo, run_id} = open("o:writer-repark-notinflight")
      run_key = {repo, run_id}

      :ok = Writer.park_run(run_key, %{stopped_by: "001", status: :failed, reason: "r"})

      assert {:error, :not_in_flight} =
               Writer.repark_run(run_key, %{stopped_by: "001", stopped_reason: "x"})

      assert read_run(run_key).stopped_reason == "r"
      Health.clear()
    end

    test "an absent run is refused" do
      assert {:error, {:absent, _}} =
               Writer.repark_run({"o:writer-repark-absent", "r000001"}, %{
                 stopped_by: "001",
                 stopped_reason: "r"
               })

      Health.clear()
    end
  end

  describe "continue_restore_failure annotation (035)" do
    @annotation %{
      refusal: "{:pack_outdated, ...}",
      restore_error: ":disk",
      at: ~U[2026-10-08 12:00:00Z]
    }

    test "annotate sets only the annotation; clear removes it" do
      {repo, run_id} = open("o:writer-annotate")
      run_key = {repo, run_id}
      before = read_run(run_key)

      assert :ok = Writer.annotate_continue_restore_failure(run_key, @annotation)
      annotated = read_run(run_key)
      assert annotated.continue_restore_failure == @annotation
      assert %{annotated | continue_restore_failure: nil} == before

      assert :ok = Writer.clear_continue_restore_failure(run_key)
      assert read_run(run_key).continue_restore_failure == nil
    end

    test "clear on an already-nil field is a no-op success" do
      {repo, run_id} = open("o:writer-annotate-clear-nil")
      run_key = {repo, run_id}

      assert :ok = Writer.clear_continue_restore_failure(run_key)
      assert read_run(run_key).continue_restore_failure == nil
    end

    test "an absent run is refused" do
      assert {:error, {:absent, _}} =
               Writer.annotate_continue_restore_failure(
                 {"o:writer-annotate-absent", "r000001"},
                 @annotation
               )

      Health.clear()
    end

    test "continue_run/1 clears the annotation" do
      {repo, run_id} = open("o:writer-annotate-continue")
      run_key = {repo, run_id}

      :ok = Writer.park_run(run_key, %{stopped_by: "001", status: :failed, reason: "r"})
      :ok = Writer.annotate_continue_restore_failure(run_key, @annotation)
      :ok = Writer.continue_run(run_key)

      assert read_run(run_key).continue_restore_failure == nil
    end

    test "end_run/2 clears the annotation" do
      {repo, run_id} = open("o:writer-annotate-end")
      run_key = {repo, run_id}

      :ok = Writer.park_run(run_key, %{stopped_by: "001", status: :failed, reason: "r"})
      :ok = Writer.annotate_continue_restore_failure(run_key, @annotation)
      :ok = Writer.end_run(run_key)

      assert read_run(run_key).continue_restore_failure == nil
    end
  end

  describe "end_run/2" do
    test "flips :parked -> :completed, outcome :ended_by_operator, still-:pending features become :never_started" do
      {repo, run_id} = open("o:writer-end", ["001", "002", "003"])
      run_key = {repo, run_id}

      Writer.record_feature_terminal(run_key, "001", :done, nil)
      :ok = Writer.park_run(run_key, %{stopped_by: "002", status: :halted, reason: "r"})

      assert :ok = Writer.end_run(run_key)

      run = read_run(run_key)
      assert run.state == :completed
      assert run.outcome == :ended_by_operator
      assert run.ended_at != nil
      # stopped_by/stopped_reason are retained, not cleared, on a deliberate end.
      assert run.stopped_by == "002"
      assert run.stopped_reason == "r"

      assert read_feature({repo, run_id, "001"}).status == :done
      assert read_feature({repo, run_id, "003"}).status == :never_started
    end

    test "ending a run that is not parked is refused" do
      {repo, run_id} = open("o:writer-end-notparked")
      run_key = {repo, run_id}

      assert {:error, :not_parked} = Writer.end_run(run_key)
      Health.clear()
    end
  end

  describe "open_run/2 refuses new work while a repository has a parked run (FR-020a, FR-020b, SC-009)" do
    test "a single open_run/2 call is aborted, naming the parked run_id" do
      repo = "o:writer-parked-guard"
      {^repo, run_id} = open(repo, ["001"])
      run_key = {repo, run_id}

      :ok = Writer.park_run(run_key, %{stopped_by: "001", status: :halted, reason: "r"})

      assert {:error, {:parked_run, ^run_id}} =
               Writer.open_run(repo, %{
                 features: features(["001"]),
                 settings: %{},
                 scope: :ad_hoc,
                 layout: %{}
               })

      Health.clear()
    end

    test "N concurrent open_run/2 calls against a parked run are ALL refused (race-free)" do
      repo = "o:writer-parked-guard-concurrent"
      {^repo, run_id} = open(repo, ["001"])
      run_key = {repo, run_id}

      :ok = Writer.park_run(run_key, %{stopped_by: "001", status: :halted, reason: "r"})

      results =
        1..12
        |> Task.async_stream(
          fn _ ->
            Writer.open_run(repo, %{
              features: features(["001"]),
              settings: %{},
              scope: :ad_hoc,
              layout: %{}
            })
          end,
          max_concurrency: 12
        )
        |> Enum.map(fn {:ok, result} -> result end)

      assert Enum.all?(results, &match?({:error, {:parked_run, ^run_id}}, &1))

      {:ok, rows} = Mnesia.transaction(fn -> Mnesia.index_read(:speckit_run, repo, :repo_id) end)
      assert length(rows) == 1

      Health.clear()
    end
  end

  describe "credential masking at the write edge (feature 060, FR-012)" do
    @npm_var "AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM"
    @secret "npm-secret-1234"
    @masked "[masked:AUTONOMOUS_REGISTRY_TOKEN_INTERNAL_NPM]"

    defp with_token(fun) do
      previous = System.get_env(@npm_var)
      System.put_env(@npm_var, @secret)

      try do
        fun.()
      after
        if previous, do: System.put_env(@npm_var, previous), else: System.delete_env(@npm_var)
      end
    end

    defp all_rows do
      for table <- Autonomous.Store.Schema.names(), row <- dump(table), do: {table, row}
    end

    defp dump(table) do
      {:ok, rows} =
        Mnesia.transaction(fn ->
          :mnesia.foldl(fn row, acc -> [row | acc] end, [], table)
        end)

      rows
    end

    defp attempt(overrides \\ %{}) do
      Map.merge(
        %{
          feature_id: "001",
          phase: :specify,
          ordinal: 1,
          step: 1,
          label: "specify",
          started_at: DateTime.utc_now(),
          ended_at: DateTime.utc_now(),
          duration_ms: 1,
          outcome: :failed,
          model: "sonnet",
          cost_usd: 0.0,
          cost_kind: :estimate
        },
        overrides
      )
    end

    test "a token in a transcript body and an attempt error is stored masked" do
      with_token(fn ->
        {repo, run_id} = open()

        :ok =
          Writer.record_phase_attempt({repo, run_id}, %{
            attempt: attempt(%{error: {:session_died, :ended_early, "boom #{@secret} end"}}),
            transcript: "npm ERR! 401 with #{@secret}"
          })

        id = {repo, run_id, "001", :specify, 1}

        {:ok, [{:speckit_transcript, ^id, body, _, _}]} =
          Mnesia.transaction(fn -> Mnesia.read(:speckit_transcript, id) end)

        assert body == "npm ERR! 401 with #{@masked}"

        {:ok, [tuple]} = Mnesia.transaction(fn -> Mnesia.read(:speckit_phase_attempt, id) end)
        refute inspect(tuple) =~ @secret
        assert inspect(tuple) =~ @masked
      end)
    end

    test "escalation text, terminal reason and clarify round are stored masked" do
      with_token(fn ->
        {repo, run_id} = open()
        run_key = {repo, run_id}

        :ok =
          Writer.record_escalation(run_key, %{
            feature_id: "001",
            kind: :escalated,
            phase: :clarify,
            reason: "needs #{@secret}",
            evidence: %{"log" => "token #{@secret}"}
          })

        {:ok, seq} =
          Writer.record_feature_awaiting(run_key, "001", %{
            round: 1,
            max_rounds: 3,
            questions_raw: "which registry? #{@secret}",
            questions: {:freeform, "which registry? #{@secret}"},
            answer_timeout_s: 60
          })

        :ok =
          Writer.answer_round(run_key, "001", %{
            seq: seq,
            answers: %{"*" => {:typed, "use #{@secret}"}},
            answered_via: :iex
          })

        :ok =
          Writer.record_feature_terminal(
            run_key,
            "001",
            :failed,
            {:session_died, :start_failed, "stderr #{@secret}"}
          )

        text = inspect(all_rows(), limit: :infinity, printable_limit: :infinity)
        refute text =~ @secret
        assert text =~ @masked

        assert read_feature({repo, run_id, "001"}).terminal_reason ==
                 {:session_died, :start_failed, "stderr #{@masked}"}
      end)
    end

    test "park reasons and checkpoints are stored masked" do
      with_token(fn ->
        {repo, run_id} = open()
        run_key = {repo, run_id}

        :ok =
          Writer.record_phase_attempt(run_key, %{
            attempt: attempt(),
            checkpoint: %{
              phase: :clarify,
              last_completed_phase: :specify,
              status: :halted,
              reason: "stopped on #{@secret}"
            }
          })

        :ok =
          Writer.park_run(run_key, %{stopped_by: "001", status: :failed, reason: "bad #{@secret}"})

        text = inspect(all_rows(), limit: :infinity, printable_limit: :infinity)
        refute text =~ @secret
        assert text =~ @masked
      end)
    end

    test "with no registry variable the value is stored unchanged" do
      previous = System.get_env(@npm_var)
      System.delete_env(@npm_var)
      on_exit(fn -> if previous, do: System.put_env(@npm_var, previous) end)

      {repo, run_id} = open()

      :ok =
        Writer.record_phase_attempt({repo, run_id}, %{
          attempt: attempt(),
          transcript: "text #{@secret}"
        })

      id = {repo, run_id, "001", :specify, 1}

      {:ok, [{:speckit_transcript, ^id, body, _, _}]} =
        Mnesia.transaction(fn -> Mnesia.read(:speckit_transcript, id) end)

      assert body == "text #{@secret}"
    end

    test "ids, atoms and numbers pass through unchanged" do
      with_token(fn ->
        {repo, run_id} = open()
        :ok = Writer.record_phase_attempt({repo, run_id}, %{attempt: attempt(%{duration_ms: 42})})

        {:ok, [tuple]} =
          Mnesia.transaction(fn ->
            Mnesia.read(:speckit_phase_attempt, {repo, run_id, "001", :specify, 1})
          end)

        {:ok, row} = Records.decode(:speckit_phase_attempt, tuple)
        assert row.duration_ms == 42
        assert row.phase == :specify
        assert row.outcome == :failed
      end)
    end

    test "no Mnesia.write in the writer bypasses the masking helper" do
      source = File.read!("lib/autonomous/store/writer.ex")
      assert [_] = Regex.scan(~r/Mnesia\.write\(/, source)
      assert source =~ "Mnesia.write(CredentialMask.mask(record, CredentialMask.pairs()))"
    end
  end
end
