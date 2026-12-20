defmodule Autonomous.Store.MigrationV10Test do
  use Autonomous.StoreCase, async: false

  alias Autonomous.{Feature, Issue, Recovery}
  alias Autonomous.Store.{Migrations, Records, Schema}

  @repo "o:issue-store"
  @other "o:issue-store-other"

  @link %Issue.Link{
    number: 42,
    url: "https://github.com/acme/ledger/issues/42",
    title: "Add CSV export",
    default_branch: "main"
  }

  defp feature(id, issue) do
    %{
      feature_id: id,
      slug: "f-#{id}",
      path: "specs/#{id}",
      number: String.to_integer(id),
      group: :ad_hoc,
      created_at: DateTime.utc_now(),
      issue: issue
    }
  end

  defp open(repo, features) do
    {:ok, run_id} =
      Writer.open_run(repo, %{features: features, settings: %{}, scope: :ad_hoc, layout: %{}})

    {repo, run_id}
  end

  test "the v10 migration is registered and issue precedes the 070 column" do
    assert Migrations.current_version() >= 10
    assert {10, description, fun} = List.keyfind(Migrations.all(), 10, 0)
    assert description =~ "speckit_feature_run.issue"
    assert is_function(fun, 0)

    assert [:issue, :workflow, :bugfix_outcomes, :verify_after_merge] =
             Enum.take(Schema.table(:speckit_feature_run).attributes, -4)

    assert %Records.FeatureRun{}.issue == nil
  end

  test "a v9 tuple plus a trailing nil decodes as a feature with no issue" do
    attrs = Schema.table(:speckit_feature_run).attributes
    v9 = attrs -- [:issue, :workflow, :bugfix_outcomes, :verify_after_merge]

    tuple =
      List.to_tuple([
        :speckit_feature_run
        | Enum.map(v9, fn
            :key -> {"o:r", "r1", "001"}
            :run_key -> {"o:r", "r1"}
            :feature_id -> "001"
            :slug -> "s"
            :path -> "p"
            :number -> 1
            :group -> :ad_hoc
            :status -> :done
            :attachments -> []
            _ -> nil
          end)
      ])

    # Migration 10's nil, then migration 13's workflow and 14's two.
    migrated = Enum.reduce(1..4, tuple, fn _, t -> Tuple.insert_at(t, tuple_size(t), nil) end)

    assert {:ok, %Records.FeatureRun{issue: nil, feature_id: "001", attachments: []}} =
             Records.decode(:speckit_feature_run, migrated)
  end

  test "v10 round trip keeps all four keys, and Recovery restores the struct" do
    run_key = open(@repo, [feature("001", @link), feature("002", nil)])
    {:ok, detail} = Query.run(run_key)
    [f1, f2] = Enum.sort_by(detail.features, & &1.feature_id)

    assert f1.issue == Issue.Link.to_record(@link)
    assert f2.issue == nil
    assert %Feature{issue: @link} = Recovery.to_feature(f1)
    assert %Feature{issue: nil} = Recovery.to_feature(f2)
  end

  test "a feature map without the key is written as nil" do
    run_key = open(@repo, [Map.delete(feature("001", nil), :issue)])
    {:ok, detail} = Query.run(run_key)
    assert [%{issue: nil}] = detail.features
  end

  test "add_features persists the link too" do
    {repo, run_id} = open(@repo, [feature("001", nil)])
    :ok = Writer.add_features({repo, run_id}, [feature("002", @link)])
    {:ok, detail} = Query.run({repo, run_id})
    f2 = Enum.find(detail.features, &(&1.feature_id == "002"))
    assert f2.issue == Issue.Link.to_record(@link)
  end

  test "issue_features/2 returns only the repository's rows for that number" do
    open(@repo, [feature("003", nil)])
    open(@other, [feature("001", @link)])
    {_, run1} = open(@repo, [feature("001", @link), feature("002", %{@link | number: 7})])

    assert {:ok, [entry]} = Query.issue_features(@repo, 42)

    assert %{
             run_id: ^run1,
             run_state: :in_flight,
             feature_id: "001",
             status: :pending,
             pr_url: nil
           } =
             entry

    assert {:ok, [%{feature_id: "002"}]} = Query.issue_features(@repo, 7)
    assert {:ok, []} = Query.issue_features(@repo, 99)
    assert {:ok, [%{feature_id: "001"}]} = Query.issue_features(@other, 42)
  end
end
