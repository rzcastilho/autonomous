defmodule Autonomous.TargetFileHarnessTest do
  # Feature 066, T028: `[run.harness]` through the host validator and `run-defaults`.
  # (The full refusal matrix, with the cross-key model rule, is feature 066 phase 4.)
  use Autonomous.TargetFileCase, async: true

  @stub_dirs Path.expand("../support/harnesses", __DIR__)

  defp with_stub(repo, toml) do
    write_target_file(repo, toml, commit: true)

    {out, status} =
      System.cmd(
        "python3",
        [
          "-I",
          Path.expand("../../scripts/target_file.py", __DIR__),
          "run-defaults",
          "--repo",
          repo
        ],
        env: [{"PYTHONDONTWRITEBYTECODE", "1"}, {"AUTONOMOUS_HARNESS_DIRS", @stub_dirs}],
        stderr_to_stdout: true
      )

    {status, out}
  end

  test "run-defaults JSON carries the harness table only when present", %{repo: repo} do
    {0, out} =
      with_stub(repo, "version = 1\n[run.harness]\ndefault = \"stub\"\nimplement = \"claude\"\n")

    assert Jason.decode!(out) == %{
             "version" => 1,
             "run" => %{"harness" => %{"default" => "stub", "implement" => "claude"}}
           }
  end

  test "no [run.harness]: the JSON is byte-identical to before 066", %{repo: repo} do
    {0, out} = with_stub(repo, "version = 1\n[run.models]\nspecify = \"opus\"\n")
    assert out == ~s({"run":{"models":{"specify":"opus"}},"version":1}\n)
    refute out =~ "harness"
  end

  test "an empty [run.harness] equals none", %{repo: repo} do
    assert {0, ""} = with_stub(repo, "version = 1\n[run.harness]\n")
  end

  test "an unknown harness is refused naming the catalog (the stub is test-only)", %{repo: repo} do
    write_target_file(repo, "version = 1\n[run.harness]\nplan = \"stub\"\n")
    {2, out} = run_target_file(repo)
    assert out =~ "run.harness.plan: is not one of claude"
    refute out =~ "stub"
  end

  test "init, an unknown key, a non-string and a non-table are refused together", %{repo: repo} do
    write_target_file(
      repo,
      "version = 1\n[run.harness]\ninit = \"claude\"\nbogus = \"claude\"\ntasks = 3\n"
    )

    {2, out} = run_target_file(repo)
    assert out =~ "3 problems"
    assert out =~ "run.harness.init: is not routable: init runs before this file exists"
    assert out =~ "run.harness.bogus: unknown key (routable keys: specify, clarify"
    assert out =~ "run.harness.tasks: must be a string"

    write_target_file(repo, "version = 1\n[run]\nharness = \"claude\"\n")
    {2, out} = run_target_file(repo)
    assert out =~ "run.harness: must be a table"
  end
end
