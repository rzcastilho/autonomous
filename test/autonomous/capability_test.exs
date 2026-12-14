defmodule Autonomous.CapabilityTest do
  use ExUnit.Case, async: false

  alias Autonomous.Capability
  alias Autonomous.DeclaredEnvironment.Capabilities

  @names [:web, :desktop, :android, :docker]

  @all %Capabilities{web: "1.65.2", desktop: true, android: true, docker: true}

  @aliases %{
    web: [
      "playwright",
      "@playwright/test",
      "playwright-core",
      "playwright browsers",
      "ms-playwright",
      "chromium",
      "chrome",
      "google-chrome",
      "firefox",
      "webkit",
      "browsers",
      "playwright_browsers_path"
    ],
    desktop: [
      "xvfb",
      "xvfb-run",
      "x11",
      "x server",
      "virtual display",
      "display",
      "novnc",
      "x11vnc",
      "vnc",
      "xdotool"
    ],
    android: [
      "android",
      "android sdk",
      "android-sdk",
      "android_home",
      "android_sdk_root",
      "adb",
      "emulator",
      "android emulator",
      "sdkmanager",
      "avdmanager",
      "platform-tools",
      "cmdline-tools"
    ],
    docker: [
      "docker",
      "docker compose",
      "docker-compose",
      "compose",
      "docker buildx",
      "buildx",
      "docker engine",
      "container engine",
      "dockerd",
      "docker_host"
    ]
  }

  test "all/0 lists the rows in registry order" do
    assert Enum.map(Capability.all(), & &1.name) == @names
  end

  test "fetch/1 returns the row, :error for an unknown name" do
    for name <- @names do
      assert {:ok, %{name: ^name}} = Capability.fetch(name)
    end

    assert Capability.fetch(:ios) == :error
  end

  test "the documented aliases are the rows' aliases" do
    for name <- @names do
      {:ok, row} = Capability.fetch(name)
      assert Enum.sort(row.aliases) == Enum.sort(@aliases[name]), "#{name}"
    end
  end

  test "on/1 lists the capabilities that are on, in registry order" do
    assert Capability.on(nil) == []
    assert Capability.on(%Capabilities{}) == []
    assert Capability.on(%Capabilities{web: "1.0.0"}) == [:web]
    assert Capability.on(%Capabilities{desktop: true}) == [:desktop]
    assert Capability.on(%Capabilities{android: true}) == [:android]
    assert Capability.on(%Capabilities{docker: true}) == [:docker]
    assert Capability.on(@all) == @names
  end

  test "match/2 matches every alias of a capability that is on" do
    for {cap, names} <- @aliases, name <- names do
      assert Capability.match(name, @all) == {:ok, cap}, name
    end
  end

  test "match/2 normalises: trim, downcase, one trailing @version, leading scope @ kept" do
    assert Capability.match("  Playwright  ", @all) == {:ok, :web}
    assert Capability.match("ADB", @all) == {:ok, :android}
    assert Capability.match("@playwright/test@1.65.2", @all) == {:ok, :web}
    assert Capability.match("@Playwright/Test", @all) == {:ok, :web}
    assert Capability.match("docker@27.0.1", @all) == {:ok, :docker}
    assert Capability.match("playwright@1.65.2@1.65.2", @all) == :none
  end

  test "match/2 refuses a web name pinned to another version" do
    assert Capability.match("playwright@1.65.2", @all) == {:ok, :web}
    assert Capability.match("playwright@1.66.0", @all) == :none
  end

  test "match/2 is :none for an off capability, an unknown name or no capabilities" do
    assert Capability.match("playwright", %Capabilities{docker: true}) == :none
    assert Capability.match("adb", %Capabilities{web: "1.65.2"}) == :none
    assert Capability.match("ffmpeg", @all) == :none
    assert Capability.match("play wright", @all) == :none
    assert Capability.match("playwright", nil) == :none
    assert Capability.match("playwright", %Capabilities{}) == :none
  end

  describe "declared/0" do
    setup do
      found = Application.fetch_env(:autonomous, :declared_environment)

      on_exit(fn ->
        case found do
          {:ok, value} -> Application.put_env(:autonomous, :declared_environment, value)
          :error -> Application.delete_env(:autonomous, :declared_environment)
        end
      end)
    end

    test "is nil when unset or malformed" do
      Application.delete_env(:autonomous, :declared_environment)
      assert Capability.declared() == nil

      Application.put_env(:autonomous, :declared_environment, "{not json")
      assert Capability.declared() == nil
    end

    test "returns the declared capabilities" do
      doc = %{
        "version" => 1,
        "tag" => "t",
        "apt" => [],
        "managers" => [],
        "setup_count" => 0,
        "capabilities" => %{
          "web" => "1.65.2",
          "desktop" => false,
          "android" => false,
          "docker" => true
        }
      }

      Application.put_env(:autonomous, :declared_environment, Jason.encode!(doc))
      assert Capability.declared() == %Capabilities{web: "1.65.2", docker: true}
    end
  end
end
