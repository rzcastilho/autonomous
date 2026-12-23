defmodule Autonomous.Store.MigrationsTest do
  use ExUnit.Case, async: true

  alias Autonomous.Store.Migrations

  test "current_version/0 is 14 (… + the bugfix fields + the bugfix routing fields)" do
    assert Migrations.current_version() == 14
  end

  test "all/0 is the v2 refusal, the v3 pr_url transform, the v4 advanced_with_findings transform, the v5 spec_number transform, the v6 clarify_round create, the v7 continue_restore_failure transform, the v8 conversations transform, the v9 attachments transform, the v10 issue transform, the v11 run_settings sources transform, the v12 phase_attempt harness transform, the v13 bugfix fields transform, and the v14 bugfix routing fields transform" do
    assert [
             {2, v2_description, v2_fun},
             {3, v3_description, v3_fun},
             {4, v4_description, v4_fun},
             {5, v5_description, v5_fun},
             {6, v6_description, v6_fun},
             {7, v7_description, v7_fun},
             {8, v8_description, v8_fun},
             {9, v9_description, v9_fun},
             {10, v10_description, v10_fun},
             {11, v11_description, v11_fun},
             {12, v12_description, v12_fun},
             {13, v13_description, v13_fun},
             {14, v14_description, v14_fun}
           ] = Migrations.all()

    assert v2_description =~ "019 clean break"
    assert is_function(v2_fun, 0)
    assert v2_fun.() == {:error, {:incompatible_record, 1}}

    assert v3_description =~ "pr_url"
    assert is_function(v3_fun, 0)

    assert v4_description =~ "advanced_with_findings"
    assert is_function(v4_fun, 0)

    assert v5_description =~ "spec_number"
    assert is_function(v5_fun, 0)

    assert v6_description =~ "speckit_clarify_round"
    assert is_function(v6_fun, 0)

    assert v7_description =~ "continue_restore_failure"
    assert is_function(v7_fun, 0)

    assert v8_description =~ "conversations"
    assert is_function(v8_fun, 0)

    assert v9_description =~ "attachments"
    assert is_function(v9_fun, 0)

    assert v10_description =~ "issue"
    assert is_function(v10_fun, 0)

    assert v11_description =~ "run_settings.sources"
    assert is_function(v11_fun, 0)

    assert v12_description =~ "speckit_phase_attempt.harness"
    assert is_function(v12_fun, 0)

    assert v13_description =~ "workflow and bugfix attempt"
    assert is_function(v13_fun, 0)

    assert v14_description =~ "bugfix outcomes"
    assert is_function(v14_fun, 0)
  end

  describe "apply_pending/1" do
    test "from a fresh schema (nil) — unreachable in practice, since Store.Boot writes the current version directly without calling apply_pending, but the function itself must not silently succeed past a registered migration" do
      assert Migrations.apply_pending(nil) == {:error, {:incompatible_record, 1}}
    end

    test "from a recorded v1 — the v2 migration refuses, naming the incompatibility (FR-023), and halts before v3 runs" do
      assert Migrations.apply_pending(1) == {:error, {:incompatible_record, 1}}
    end

    test "from the current version — nothing pending, succeeds as a no-op" do
      assert Migrations.apply_pending(Migrations.current_version()) == :ok
      assert Migrations.apply_pending(Migrations.current_version() + 1) == :ok
    end
  end

  # Real-store migration (quickstart.md §6, SC-005): boots in an isolated
  # subprocess against its own temp directory, same technique as
  # `Store.BootTest`, so it never touches the suite's shared live store.
  @tag :integration
  test "a recorded v4 schema migrates to v5 in place — every row survives and spec_number backfills from number" do
    dir = tmp_dir("v4_migrated")

    output =
      boot_script(dir, """
      alias Autonomous.Store.{Mnesia, Records, Schema}

      v10 = Schema.table(:speckit_feature_run).attributes
      v4 =
        v10 --
          [:spec_number, :attachments, :issue, :workflow, :bugfix_outcomes, :verify_after_merge]

      # Reshape the live table back into the v4 record it would have on disk
      # (spec_number, attachments, issue, workflow, bugfix_outcomes and verify_after_merge
      # are the six trailing attributes), then write two rows through that older shape.
      Mnesia.transform_table(
        :speckit_feature_run,
        fn t -> t |> Tuple.to_list() |> Enum.drop(-6) |> List.to_tuple() end,
        v4
      )

      # ...and the run table back to its v6 shape, so migration 7 has a real
      # attribute to append.
      run_v6 = List.delete(Schema.table(:speckit_run).attributes, :continue_restore_failure)
      Mnesia.transform_table(:speckit_run, &Tuple.delete_at(&1, tuple_size(&1) - 1), run_v6)

      # ...and the phase-attempt table back to its v7 shape for migration 8.
      pa_v7 =
        Schema.table(:speckit_phase_attempt).attributes --
          [:conversations, :harness, :bugfix_attempt]

      Mnesia.transform_table(
        :speckit_phase_attempt,
        fn t -> t |> Tuple.to_list() |> Enum.drop(-3) |> List.to_tuple() end,
        pa_v7
      )

      # ...and the checkpoint table back to its v12 shape for migration 13.
      cp_v12 =
        Schema.table(:speckit_checkpoint).attributes -- [:bugfix_attempt, :bugfix_refix]

      Mnesia.transform_table(
        :speckit_checkpoint,
        fn t -> t |> Tuple.to_list() |> Enum.drop(-2) |> List.to_tuple() end,
        cp_v12
      )

      # ...and run_settings back to its v10 shape for migration 11.
      rs_v10 = List.delete(Schema.table(:speckit_run_settings).attributes, :sources)
      Mnesia.transform_table(:speckit_run_settings, &Tuple.delete_at(&1, tuple_size(&1) - 1), rs_v10)

      row = fn feature_id, number ->
        List.to_tuple([:speckit_feature_run | Enum.map(v4, fn
          :key -> {"o:repo", "r000001", feature_id}
          :run_key -> {"o:repo", "r000001"}
          :feature_id -> feature_id
          :slug -> "core-ledger"
          :number -> number
          :status -> :done
          _ -> nil
        end)])
      end

      Mnesia.transaction(fn ->
        Mnesia.write(row.("001", 1))
        Mnesia.write(row.("002", 2))
        Mnesia.write({:speckit_meta, :schema_version, 4})
      end)

      case Autonomous.Store.Boot.start!(#{inspect(dir)}) do
        :ok -> IO.puts("SECOND_BOOT_OK")
        {:error, reason} -> IO.puts("SECOND_BOOT_ERROR " <> inspect(reason))
      end

      {:ok, version} = Mnesia.transaction(fn ->
        Mnesia.read(:speckit_meta, :schema_version)
      end)
      IO.puts("VERSION_AFTER " <> inspect(version))

      {:ok, rows} = Mnesia.transaction(fn ->
        [Mnesia.read(:speckit_feature_run, {"o:repo", "r000001", "001"}),
         Mnesia.read(:speckit_feature_run, {"o:repo", "r000001", "002"})]
      end)

      [[t1], [t2]] = rows
      {:ok, f1} = Records.decode(:speckit_feature_run, t1)
      {:ok, f2} = Records.decode(:speckit_feature_run, t2)
      IO.puts("MIGRATED " <> inspect({f1.feature_id, f1.number, f1.spec_number, f1.status}))
      IO.puts("MIGRATED " <> inspect({f2.feature_id, f2.number, f2.spec_number, f2.status}))
      """)

    assert output =~ "BOOT_OK"
    assert output =~ "SECOND_BOOT_OK"
    assert output =~ "VERSION_AFTER [{:speckit_meta, :schema_version, 14}]"
    # Nothing dropped or truncated; each row's spec_number equals its own
    # :number (FR-007) — a backfill, not an invented value.
    assert output =~ ~s(MIGRATED {"001", 1, 1, :done})
    assert output =~ ~s(MIGRATED {"002", 2, 2, :done})
  end

  @tag :integration
  test "a recorded v6 schema migrates to v7 — every run row gets a nil continue_restore_failure" do
    dir = tmp_dir("v6_migrated")

    output =
      boot_script(dir, """
      alias Autonomous.Store.{Mnesia, Records, Schema}

      v6 = List.delete(Schema.table(:speckit_run).attributes, :continue_restore_failure)
      Mnesia.transform_table(:speckit_run, &Tuple.delete_at(&1, tuple_size(&1) - 1), v6)

      row =
        List.to_tuple([:speckit_run | Enum.map(v6, fn
          :key -> {"o:repo", "r000001"}
          :repo_id -> "o:repo"
          :run_id -> "r000001"
          :state -> :parked
          :outcome_index -> :none
          :started_at -> DateTime.utc_now()
          :spend_usd -> 0.0
          :record_complete? -> false
          :scope -> :ad_hoc
          :layout -> %{}
          :schema_version -> 6
          _ -> nil
        end)])

      Mnesia.transaction(fn ->
        Mnesia.write(row)
        Mnesia.write({:speckit_meta, :schema_version, 6})
      end)

      case Autonomous.Store.Boot.start!(#{inspect(dir)}) do
        :ok -> IO.puts("SECOND_BOOT_OK")
        {:error, reason} -> IO.puts("SECOND_BOOT_ERROR " <> inspect(reason))
      end

      {:ok, [tuple]} = Mnesia.transaction(fn -> Mnesia.read(:speckit_run, {"o:repo", "r000001"}) end)
      {:ok, run} = Records.decode(:speckit_run, tuple)
      IO.puts("MIGRATED " <> inspect({run.run_id, run.state, run.continue_restore_failure}))
      """)

    assert output =~ "SECOND_BOOT_OK"
    assert output =~ ~s(MIGRATED {"r000001", :parked, nil})
  end

  @tag :integration
  test "a recorded v8 schema migrates to v9 — every feature row gets nil attachments" do
    dir = tmp_dir("v8_migrated")

    output =
      boot_script(dir, """
      alias Autonomous.Store.{Mnesia, Records, Schema}

      v8 =
        Schema.table(:speckit_feature_run).attributes --
          [:attachments, :issue, :workflow, :bugfix_outcomes, :verify_after_merge]

      Mnesia.transform_table(
        :speckit_feature_run,
        fn t -> t |> Tuple.to_list() |> Enum.drop(-5) |> List.to_tuple() end,
        v8
      )

      row =
        List.to_tuple([:speckit_feature_run | Enum.map(v8, fn
          :key -> {"o:repo", "r000001", "001"}
          :run_key -> {"o:repo", "r000001"}
          :feature_id -> "001"
          :slug -> "core-ledger"
          :number -> 1
          :spec_number -> 1
          :status -> :done
          _ -> nil
        end)])

      Mnesia.transaction(fn ->
        Mnesia.write(row)
        Mnesia.write({:speckit_meta, :schema_version, 8})
      end)

      case Autonomous.Store.Boot.start!(#{inspect(dir)}) do
        :ok -> IO.puts("SECOND_BOOT_OK")
        {:error, reason} -> IO.puts("SECOND_BOOT_ERROR " <> inspect(reason))
      end

      {:ok, [tuple]} = Mnesia.transaction(fn -> Mnesia.read(:speckit_feature_run, {"o:repo", "r000001", "001"}) end)
      {:ok, f} = Records.decode(:speckit_feature_run, tuple)
      IO.puts("MIGRATED " <> inspect({f.feature_id, f.status, f.spec_number, f.attachments}))
      """)

    assert output =~ "SECOND_BOOT_OK"
    assert output =~ ~s(MIGRATED {"001", :done, 1, nil})
  end

  # A node killed after a transform committed but before the version write reached disk
  # restarts with migrated tables under the old version. Every migration must be re-runnable.
  for {label, checkpoint_drop} <- [{"all of v13", 1}, {"only part of v13", 2}] do
    @tag :boot_subprocess
    test "a recorded v12 whose tables already carry #{label} boots, keeps its rows and records the current version" do
      dir = tmp_dir("lost_stamp")

      output =
        boot_script(dir, """
        alias Autonomous.Store.{Mnesia, Records, Schema}

        shrink = fn table, n ->
          attributes = Enum.drop(Schema.table(table).attributes, -n)
          drop = fn t -> t |> Tuple.to_list() |> Enum.drop(-n) |> List.to_tuple() end
          :ok = Mnesia.transform_table(table, drop, attributes)
          attributes
        end

        v13 = shrink.(:speckit_feature_run, 2)
        shrink.(:speckit_checkpoint, #{unquote(checkpoint_drop)})

        row =
          List.to_tuple([:speckit_feature_run | Enum.map(v13, fn
            :key -> {"o:repo", "r000001", "001"}
            :run_key -> {"o:repo", "r000001"}
            :feature_id -> "001"
            :status -> :done
            :workflow -> :bugfix
            _ -> nil
          end)])

        {:ok, _} = Mnesia.transaction(fn ->
          Mnesia.write(row)
          Mnesia.write({:speckit_meta, :schema_version, 12})
        end)

        case Autonomous.Store.Boot.start!(#{inspect(dir)}) do
          :ok -> IO.puts("SECOND_BOOT_OK")
          {:error, reason} -> IO.puts("SECOND_BOOT_ERROR " <> inspect(reason))
        end

        {:ok, {version, [tuple]}} = Mnesia.transaction(fn ->
          {Mnesia.read(:speckit_meta, :schema_version),
           Mnesia.read(:speckit_feature_run, {"o:repo", "r000001", "001"})}
        end)

        IO.puts("VERSION_AFTER " <> inspect(version))
        {:ok, f} = Records.decode(:speckit_feature_run, tuple)
        IO.puts("MIGRATED " <> inspect({f.feature_id, f.status, f.workflow, f.bugfix_outcomes}))
        """)

      assert output =~ "SECOND_BOOT_OK"
      assert output =~ "VERSION_AFTER [{:speckit_meta, :schema_version, 14}]"
      assert output =~ ~s(MIGRATED {"001", :done, :bugfix, nil})
    end
  end

  @tag :integration
  test "a v1 directory still aborts by name — migration 5 never runs past the 019 refusal" do
    dir = tmp_dir("v1_still_refused")

    output =
      boot_script(dir, """
      Autonomous.Store.Mnesia.transaction(fn ->
        Autonomous.Store.Mnesia.write({:speckit_meta, :schema_version, 1})
      end)

      case Autonomous.Store.Boot.start!(#{inspect(dir)}) do
        :ok -> IO.puts("SECOND_BOOT_OK")
        {:error, reason} -> IO.puts("SECOND_BOOT_ERROR " <> inspect(reason))
      end
      """)

    assert output =~ "BOOT_OK"
    assert output =~ "SECOND_BOOT_ERROR {:incompatible_record, 1}"
  end

  # ---- helpers (mirrors Store.BootTest) --------------------------------

  defp tmp_dir(label) do
    Path.join(
      System.tmp_dir!(),
      "speckit_migrations_test_#{label}_#{System.unique_integer([:positive])}"
    )
  end

  defp boot_script(dir, extra_code) do
    script = """
    Application.put_env(:autonomous, :store_dir, #{inspect(dir)})

    case Autonomous.Store.Boot.start!() do
      :ok -> IO.puts("BOOT_OK")
      {:error, reason} -> IO.puts("BOOT_ERROR " <> inspect(reason))
    end

    #{extra_code}
    """

    {output, _exit_status} =
      System.cmd("mix", ["run", "--no-start", "-e", script],
        env: [{"MIX_ENV", "test"}],
        stderr_to_stdout: true
      )

    File.rm_rf(dir)
    output
  end
end
