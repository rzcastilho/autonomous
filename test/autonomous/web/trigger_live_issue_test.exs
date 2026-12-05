defmodule Autonomous.Web.TriggerLiveIssueTest do
  # Same constraints as TriggerLiveTest: app env + the named Coordinator.
  use Autonomous.StoreCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Autonomous.{Coordinator, Issue}

  @endpoint Autonomous.Web.Endpoint
  @target %{host: "example.com", owner: "test", repo: "t"}

  setup do
    prior =
      for k <- [:repo, :breakdown_dir, :console_test_runner, :console_test_issue_opts],
          do: {k, Application.get_env(:autonomous, k)}

    on_exit(fn ->
      for {k, v} <- prior do
        if is_nil(v),
          do: Application.delete_env(:autonomous, k),
          else: Application.put_env(:autonomous, k, v)
      end

      if pid = Process.whereis(Coordinator), do: GenServer.stop(pid)
    end)

    tmp = Path.join(System.tmp_dir!(), "trigger_issue_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    {_, 0} = System.cmd("git", ["init", "-q", tmp])

    {_, 0} =
      System.cmd("git", ["-C", tmp, "remote", "add", "origin", "git@example.com:test/t.git"])

    on_exit(fn -> File.rm_rf(tmp) end)
    Application.put_env(:autonomous, :repo, tmp)
    Application.put_env(:autonomous, :breakdown_dir, "docs/breakdown")

    me = self()

    Application.put_env(:autonomous, :console_test_runner, fn feature, notify ->
      send(me, {:started, feature})
      notify.(feature.id, :done, nil)
    end)

    issue = %Issue{
      number: 42,
      title: "Add CSV export",
      body: "Export it.\n",
      labels: [],
      url: "https://example.com/test/t/issues/42"
    }

    Application.put_env(:autonomous, :console_test_issue_opts,
      target_repo: @target,
      issue_reader: fn _target, n ->
        send(me, {:read, n})
        if n == 42, do: {:ok, issue, "main"}, else: {:error, {:not_found, n}}
      end,
      pr_state: fn _ -> {:ok, :merged} end
    )

    {:ok, view, _html} = live(Phoenix.ConnTest.build_conn(), "/trigger")
    render_click(view, "set_mode", %{"mode" => "single_spec"})
    {:ok, view: view}
  end

  test "the issue field renders with its real option name and placeholder", %{view: view} do
    html = render(view)
    assert html =~ ~s(name="issue")
    assert html =~ ~s(placeholder="42, #42 or issue URL")
    assert html =~ "console-input"
    assert html =~ ~r/<label[^>]*data-field="issue"[^>]*>\s*issue/
    refute html =~ "optional when issue is set"
  end

  test "a malformed value shows a field error and makes no read", %{view: view} do
    html = render_change(view, "update_description", %{"description" => "", "issue" => "abc"})
    assert html =~ ~s(data-error="issue")
    assert html =~ "not an issue reference"
    render_async(view)
    refute_received {:read, _}
  end

  test "a pull request URL shows the field error", %{view: view} do
    html =
      render_change(view, "update_description", %{
        "description" => "",
        "issue" => "https://example.com/test/t/pull/7"
      })

    assert html =~ "#7 is a pull request"
    refute_received {:read, _}
  end

  test "a valid value reads asynchronously then previews id-slug and #N", %{view: view} do
    html = render_change(view, "update_description", %{"description" => "", "issue" => "#42"})
    assert html =~ "reading issue #42…"
    assert html =~ "optional when issue is set"

    html = render_async(view)
    assert_received {:read, 42}
    refute html =~ "reading issue"
    assert html =~ ~s(data-preview="issue")
    assert html =~ "#42"
    assert html =~ "001"
    assert html =~ "add-csv-export"
  end

  test "an unusable issue shows the formatted refusal and no preview", %{view: view} do
    render_change(view, "update_description", %{"description" => "", "issue" => "43"})
    html = render_async(view)
    assert html =~ ~s(data-error="issue-preview")
    assert html =~ "issue #43 was not found"
    refute html =~ ~s(data-preview="issue")
  end

  test "clearing the field drops the issue state", %{view: view} do
    render_change(view, "update_description", %{"description" => "", "issue" => "42"})
    render_async(view)
    html = render_change(view, "update_description", %{"description" => "", "issue" => ""})
    refute html =~ ~s(data-preview="issue")
    refute html =~ "optional when issue is set"
  end

  test "both fields blank keeps the existing description error", %{view: view} do
    html = render_submit(view, "start_single_spec", %{"description" => "  ", "issue" => ""})
    assert html =~ "Description is required"
    refute_received {:started, _}
  end

  test "an invalid issue at start is refused with the field error", %{view: view} do
    html = render_submit(view, "start_single_spec", %{"description" => "text", "issue" => "nope"})
    assert html =~ ~s(data-error="issue")
    refute_received {:started, _}
  end

  test "start with only an issue passes :issue and no description", %{view: view} do
    render_change(view, "update_description", %{"description" => "", "issue" => "42"})
    render_async(view)

    result = render_submit(view, "start_single_spec", %{"description" => "", "issue" => "42"})
    {:ok, _mc, html} = follow_redirect(result, Phoenix.ConnTest.build_conn())

    assert html =~ "Feature started: Autonomous.run_spec/2 001-add-csv-export (issue #42)"
    assert_receive {:started, feature}, 5_000
    assert feature.slug == "add-csv-export"
    assert %Issue.Link{number: 42, default_branch: "main"} = feature.issue
  end

  test "start with an issue and notes also works", %{view: view} do
    result =
      render_submit(view, "start_single_spec", %{
        "description" => "Use semicolons",
        "issue" => "#42"
      })

    {:ok, _mc, html} = follow_redirect(result, Phoenix.ConnTest.build_conn())
    assert html =~ "(issue #42)"
    assert_receive {:started, %{issue: %Issue.Link{number: 42}}}, 5_000
  end

  test "an issue refusal at start shows the formatted reason", %{view: view} do
    html = render_submit(view, "start_single_spec", %{"description" => "", "issue" => "43"})
    assert html =~ "issue #43 was not found"
    refute_received {:started, _}
  end

  test "a blank issue field starts exactly as before", %{view: view} do
    result =
      render_submit(view, "start_single_spec", %{
        "description" => "Add a health check",
        "issue" => ""
      })

    {:ok, _mc, html} = follow_redirect(result, Phoenix.ConnTest.build_conn())
    assert html =~ "Feature started"
    refute html =~ "(issue #"
    assert_receive {:started, feature}, 5_000
    assert feature.issue == nil
    refute_received {:read, _}
  end
end
