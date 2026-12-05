defmodule Autonomous.Store.MigrationV11Test do
  use Autonomous.StoreCase, async: false

  alias Autonomous.Store.{Export, Migrations, Records, Schema}

  @repo "o:sources-store"

  defp open(settings, sources) do
    attrs = %{features: [], settings: settings, scope: :ad_hoc, layout: %{}}
    attrs = if sources == :omit, do: attrs, else: Map.put(attrs, :sources, sources)
    {:ok, run_id} = Writer.open_run(@repo, attrs)
    {@repo, run_id}
  end

  test "the v11 migration is registered and sources is the last attribute" do
    assert Migrations.current_version() >= 11
    assert {11, description, fun} = List.keyfind(Migrations.all(), 11, 0)
    assert description =~ "speckit_run_settings.sources"
    assert is_function(fun, 0)
    assert List.last(Schema.table(:speckit_run_settings).attributes) == :sources
    assert %Records.RunSettings{}.sources == nil
  end

  test "a v10 tuple plus a trailing nil decodes as a record with no sources" do
    key = {@repo, "r1"}
    v10 = {:speckit_run_settings, key, %{"plan_stack" => nil}, DateTime.utc_now()}
    migrated = Tuple.insert_at(v10, tuple_size(v10), nil)

    assert {:ok, %Records.RunSettings{sources: nil, run_key: ^key}} =
             Records.decode(:speckit_run_settings, migrated)
  end

  test "a v10-shaped tuple (no trailing field) is refused as damaged, never coerced" do
    v10 = {:speckit_run_settings, {@repo, "r1"}, %{}, DateTime.utc_now()}
    assert {:error, {:damaged, _, _}} = Records.decode(:speckit_run_settings, v10)
  end

  test "open_run round-trips sources; omitting them stores nil" do
    sources = %{"plan_stack" => "file", "clarify_max_rounds" => "run_option"}
    run_key = open(%{}, sources)
    assert {:ok, %{sources: ^sources}} = Query.run(run_key)

    other = open(%{}, :omit)
    assert {:ok, %{sources: nil}} = Query.run(other)
  end

  test "record_resume_sources merges, keeps other keys, and never rewrites settings" do
    settings = %{"plan_stack" => ["a"], "clarify_max_rounds" => 3}
    run_key = open(settings, %{"plan_stack" => "file", "clarify_max_rounds" => "run_option"})

    assert :ok = Writer.record_resume_sources(run_key, %{"plan_stack" => "recorded"})
    assert {:ok, detail} = Query.run(run_key)
    assert detail.sources == %{"plan_stack" => "recorded", "clarify_max_rounds" => "run_option"}
    assert detail.settings == settings
  end

  test "record_resume_sources on a nil record starts from the update" do
    run_key = open(%{}, :omit)
    assert :ok = Writer.record_resume_sources(run_key, %{"plan_stack" => "default"})
    assert {:ok, %{sources: %{"plan_stack" => "default"}}} = Query.run(run_key)
  end

  test "replace_sources restores the previous value exactly, including nil" do
    run_key = open(%{}, %{"plan_stack" => "file"})
    :ok = Writer.record_resume_sources(run_key, %{"plan_stack" => "recorded"})
    :ok = Writer.replace_sources(run_key, %{"plan_stack" => "file"})
    assert {:ok, %{sources: %{"plan_stack" => "file"}}} = Query.run(run_key)

    :ok = Writer.replace_sources(run_key, nil)
    assert {:ok, %{sources: nil}} = Query.run(run_key)
  end

  test "record_resume_sources on an unknown run aborts absent" do
    assert {:error, {:absent, _}} = Writer.record_resume_sources({@repo, "r999"}, %{"a" => "b"})
  end

  describe "export" do
    defp input(sources) do
      now = ~U[2026-11-25 10:00:00Z]

      %{
        exported_at: now,
        app_version: "0.0.0",
        schema_version: Migrations.current_version(),
        repo_id: @repo,
        origin: nil,
        run: %{
          run_id: "r000001",
          state: :completed,
          outcome: :done,
          started_at: now,
          ended_at: now,
          duration_ms: 1,
          spend_usd: 0.0,
          record_complete?: true,
          halt_reason: nil,
          stopped_by: nil,
          stopped_reason: nil,
          scope: :ad_hoc,
          superseded_by: nil
        },
        settings: %{},
        sources: sources,
        amendments: [],
        cost_entries: [],
        features: []
      }
    end

    defp decode(i), do: i |> Export.encode() |> IO.iodata_to_binary() |> Jason.decode!()

    test "carries settings_sources, the current schema version, and null for a pre-v11 record" do
      doc = decode(input(%{"plan_stack" => "file"}))
      assert doc["run"]["settings_sources"] == %{"plan_stack" => "file"}
      assert doc["producer"]["schema_version"] == Migrations.current_version()

      assert decode(input(nil))["run"]["settings_sources"] == nil
    end

    test "an input without the key (pre-059 caller) exports null" do
      assert decode(Map.delete(input(nil), :sources))["run"]["settings_sources"] == nil
    end
  end
end
