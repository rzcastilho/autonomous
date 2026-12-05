defmodule Autonomous.TargetFileAptGrammarTest do
  @moduledoc """
  `target_file.py` owns the apt grammar (feature 052, R7). Feature 064 retired the wrapper's
  `--apt` flag and its `add_apt` copy of the pattern, so the validator is the only place left.
  """
  use ExUnit.Case, async: true

  @wrapper Path.expand("../../scripts/autonomous", __DIR__)
  @validator Path.expand("../../scripts/target_file.py", __DIR__)

  test "the apt package pattern lives only in the validator" do
    assert File.read!(@validator) =~ ~r/APT_RE = re\.compile\(r"\^\[a-z0-9\]/
    refute File.read!(@wrapper) =~ ~r/grep -Eq '\^\[a-z0-9\]/
    refute File.read!(@wrapper) =~ "add_apt"
  end
end
