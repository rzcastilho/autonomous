defmodule Autonomous.NeedsHuman.ScanTest do
  use ExUnit.Case, async: true

  alias Autonomous.NeedsHuman.Scan

  @feature %{id: "003", slug: "billing"}

  setup do
    path = Path.join(System.tmp_dir!(), "scan_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(path)
    on_exit(fn -> File.rm_rf!(path) end)
    {:ok, path: path}
  end

  defp write_spec(path, dir, content) do
    full = Path.join([path, "specs", dir])
    File.mkdir_p!(full)
    File.write!(Path.join(full, "spec.md"), content)
  end

  test "marker present returns the dependency names", %{path: path} do
    write_spec(
      path,
      "003-billing",
      "# spec\n\n## NEEDS HUMAN\n\n- `libpq-dev` — headers\n- `protoc`\n"
    )

    assert Scan.missing_dependencies(%{path: path}, @feature) == ["libpq-dev", "protoc"]
  end

  test "marker with no parseable bullets returns an empty list", %{path: path} do
    write_spec(path, "003-billing", "## NEEDS HUMAN\n\nsomething is unclear\n")
    assert Scan.missing_dependencies(%{path: path}, @feature) == []
  end

  test "no marker returns nil", %{path: path} do
    write_spec(path, "003-billing", "# spec\n\nall good\n")
    assert Scan.missing_dependencies(%{path: path}, @feature) == nil
  end

  test "absent spec.md returns nil", %{path: path} do
    File.mkdir_p!(Path.join([path, "specs", "003-billing"]))
    assert Scan.missing_dependencies(%{path: path}, @feature) == nil
  end

  test "no worktree path returns nil" do
    assert Scan.missing_dependencies(nil, @feature) == nil
    assert Scan.missing_dependencies(%{path: nil}, @feature) == nil
  end

  test "another feature's marker in a stacked worktree is ignored", %{path: path} do
    write_spec(path, "002-other", "## NEEDS HUMAN\n\n- `protoc`\n")
    write_spec(path, "003-billing", "# spec\n\nclean\n")
    assert Scan.missing_dependencies(%{path: path}, @feature) == nil
  end
end
