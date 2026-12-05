defmodule Autonomous.SessionPathTest do
  @moduledoc """
  Feature 053: the contract table of `contracts/session-path.md`
  (`Session PATH prefix` in `data-model.md`).
  """
  use ExUnit.Case, async: true

  alias Autonomous.SessionPath

  defp env(volume, target, path) do
    %{"AUTONOMOUS_VOLUME_PATH" => volume, "AUTONOMOUS_TARGET_PATH" => target, "PATH" => path}
  end

  test "nil when both prefixes are unset" do
    assert SessionPath.prefixed(env(nil, nil, "/app/erts/bin:/usr/bin")) == nil
    assert SessionPath.prefixed(%{}) == nil
  end

  test "nil when both prefixes are empty" do
    assert SessionPath.prefixed(env("", "", "/usr/bin")) == nil
    assert SessionPath.prefixed(env(":", "::", "/usr/bin")) == nil
  end

  test "target dirs come before the inherited PATH" do
    assert SessionPath.prefixed(env(nil, "/opt/m/shims", "/app/erts/bin:/usr/bin")) ==
             "/opt/m/shims:/app/erts/bin:/usr/bin"
  end

  test "order is volume, target, inherited" do
    assert SessionPath.prefixed(env("/v/go/bin", "/opt/m/shims", "/usr/bin:/bin")) ==
             "/v/go/bin:/opt/m/shims:/usr/bin:/bin"
  end

  test "the first occurrence of a directory is kept" do
    assert SessionPath.prefixed(
             env("/v/go/bin", "/opt/m/shims", "/v/go/bin:/opt/m/shims:/usr/bin")
           ) ==
             "/v/go/bin:/opt/m/shims:/usr/bin"

    assert SessionPath.prefixed(env(nil, "/a:/b:/a", "/b:/c")) == "/a:/b:/c"
  end

  test "empty segments are dropped" do
    assert SessionPath.prefixed(env("/v/bin:", ":/t/bin", "/usr/bin::/bin")) ==
             "/v/bin:/t/bin:/usr/bin:/bin"
  end

  test "a prefix with no inherited PATH is just the prefix" do
    assert SessionPath.prefixed(env(nil, "/t/bin", nil)) == "/t/bin"
  end
end
