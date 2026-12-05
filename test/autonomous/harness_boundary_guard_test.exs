defmodule Autonomous.HarnessBoundaryGuardTest do
  # FR-003 / SC-006: one module names the harness. A second one fails the build.
  use ExUnit.Case, async: true

  @root Path.expand("../..", __DIR__)

  test "only lib/autonomous/harness.ex names Jido.Harness, Jido.Claude or ClaudeAgentSDK" do
    hits =
      for path <- Path.wildcard(Path.join(@root, "lib/**/*.ex")),
          Regex.match?(~r/Jido\.Harness|Jido\.Claude|ClaudeAgentSDK/, File.read!(path)),
          do: Path.relative_to(path, @root)

    assert hits == ["lib/autonomous/harness.ex"]
  end
end
