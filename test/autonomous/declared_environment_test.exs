defmodule Autonomous.DeclaredEnvironmentTest do
  @moduledoc """
  Feature 054: the pure decoder of `AUTONOMOUS_DECLARED_ENV` (contracts/declared-environment.md)
  and the guard that no `lib/` code reads `.autonomous.toml` (FR-005).
  """
  # `current/0` reads app env.
  use ExUnit.Case, async: false

  alias Autonomous.DeclaredEnvironment, as: DE
  alias Autonomous.DeclaredEnvironment.Manager

  @valid %{
    "version" => 1,
    "tag" => "autonomous-target-x:0123456789abcdef",
    "apt" => ["git", "curl", "git"],
    "managers" => [
      %{
        "name" => "mise",
        "files" => ["mise.toml"],
        "path" => ["/a", "/b"],
        "env" => [["Z", "1"], ["A", "2"]]
      },
      %{"name" => "mise"}
    ],
    "setup_count" => 2
  }

  defp parse(doc), do: doc |> Jason.encode!() |> DE.parse()

  test "valid decode keeps order and duplicates" do
    assert {:ok, %DE{} = de} = parse(@valid)
    assert de.tag == "autonomous-target-x:0123456789abcdef"
    assert de.packages == ["git", "curl", "git"]
    assert de.setup_count == 2

    assert [
             %Manager{name: "mise", files: ["mise.toml"], path: ["/a", "/b"], env: env},
             %Manager{name: "mise"}
           ] = de.managers

    assert env == [{"Z", "1"}, {"A", "2"}]
  end

  test "unknown keys are dropped at every level" do
    doc =
      @valid
      |> Map.put("extra", 1)
      |> Map.update!("managers", fn [m | rest] ->
        [m |> Map.put("run", ["x"]) |> Map.put("install", ["curl x | sh"]) | rest]
      end)

    assert {:ok, %DE{managers: [%Manager{} = m | _]} = de} = parse(doc)
    refute Map.has_key?(Map.from_struct(de), :extra)
    refute Map.has_key?(Map.from_struct(m), :install)
    refute Map.has_key?(Map.from_struct(m), :run)
  end

  test "optional manager lists default to []" do
    assert {:ok, %DE{managers: [_, %Manager{files: [], path: [], env: []}]}} = parse(@valid)
  end

  test "empty packages, managers and zero setup are values" do
    doc = %{"version" => 1, "tag" => "t:1", "apt" => [], "managers" => [], "setup_count" => 0}
    assert {:ok, %DE{packages: [], managers: [], setup_count: 0}} = parse(doc)
  end

  describe "capabilities (feature 055)" do
    alias Autonomous.DeclaredEnvironment.Capabilities

    @caps %{"web" => "1.49.1", "desktop" => false, "android" => false, "docker" => true}

    test "absent decodes as all off, never an error (FR-022)" do
      assert {:ok, %DE{capabilities: caps}} = parse(@valid)
      assert caps == %Capabilities{}
      assert caps == %Capabilities{web: nil, desktop: false, android: false, docker: false}
    end

    test "present decodes web version and booleans" do
      assert {:ok, %DE{capabilities: caps}} = parse(Map.put(@valid, "capabilities", @caps))
      assert caps == %Capabilities{web: "1.49.1", desktop: false, android: false, docker: true}

      off = %{@caps | "web" => nil}

      assert {:ok, %DE{capabilities: %Capabilities{web: nil}}} =
               parse(Map.put(@valid, "capabilities", off))
    end

    test "anything else is a malformed capabilities error" do
      for bad <- [
            "x",
            [],
            nil,
            Map.delete(@caps, "docker"),
            %{@caps | "desktop" => "yes"},
            %{@caps | "web" => true},
            %{@caps | "web" => "1.49"},
            %{@caps | "web" => "^1.49.1"}
          ] do
        assert parse(Map.put(@valid, "capabilities", bad)) ==
                 {:error, "missing or malformed capabilities"},
               inspect(bad)
      end
    end

    test "extra keys inside capabilities and unknown top-level keys are ignored" do
      doc =
        @valid
        |> Map.put("capabilities", Map.put(@caps, "gpu", true))
        |> Map.put("future", 1)

      assert {:ok, %DE{capabilities: %Capabilities{web: "1.49.1", docker: true}}} = parse(doc)
    end
  end

  describe "unavailable reasons" do
    test "nil and empty" do
      assert DE.parse(nil) == {:error, "AUTONOMOUS_DECLARED_ENV is not set"}
      assert DE.parse("") == {:error, "AUTONOMOUS_DECLARED_ENV is not set"}
    end

    test "invalid JSON and non-object" do
      assert DE.parse("{not json") == {:error, "AUTONOMOUS_DECLARED_ENV is not valid JSON"}
      assert DE.parse("[1]") == {:error, "unexpected shape"}
      assert DE.parse("\"x\"") == {:error, "unexpected shape"}
    end

    test "version" do
      assert parse(Map.delete(@valid, "version")) == {:error, "missing version"}
      assert parse(%{@valid | "version" => 2}) == {:error, "unsupported version 2"}
      assert parse(%{@valid | "version" => "x"}) == {:error, "unsupported version x"}
      assert parse(%{@valid | "version" => [1]}) == {:error, "unsupported version (non-scalar)"}
    end

    test "required keys" do
      for key <- ~w(tag apt managers setup_count) do
        assert parse(Map.delete(@valid, key)) == {:error, "missing or malformed #{key}"}
      end

      assert parse(%{@valid | "tag" => 3}) == {:error, "missing or malformed tag"}
      assert parse(%{@valid | "tag" => ""}) == {:error, "missing or malformed tag"}
      assert parse(%{@valid | "apt" => [1]}) == {:error, "missing or malformed apt"}
      assert parse(%{@valid | "managers" => %{}}) == {:error, "missing or malformed managers"}

      assert parse(%{@valid | "setup_count" => -1}) ==
               {:error, "missing or malformed setup_count"}

      assert parse(%{@valid | "setup_count" => "2"}) ==
               {:error, "missing or malformed setup_count"}
    end

    test "manager entries, 1-based" do
      managers = fn second -> [Enum.at(@valid["managers"], 0), second] end

      assert parse(%{@valid | "managers" => managers.("x")}) ==
               {:error, "missing or malformed managers[2]"}

      assert parse(%{@valid | "managers" => managers.(%{})}) ==
               {:error, "missing or malformed managers[2].name"}

      for key <- ~w(files path env) do
        bad = %{"name" => "m", key => "nope"}

        assert parse(%{@valid | "managers" => managers.(bad)}) ==
                 {:error, "missing or malformed managers[2].#{key}"}
      end

      bad_pair = %{"name" => "m", "env" => [["A"]]}

      assert parse(%{@valid | "managers" => managers.(bad_pair)}) ==
               {:error, "missing or malformed managers[2].env"}
    end
  end

  describe "target file guard (FR-005)" do
    @file_access ~r/File\.(read!?|stream!|open|exists\?)|Path\.(join|expand)/

    test "nothing under lib/ reads .autonomous.toml" do
      hits =
        for path <- Path.wildcard("lib/**/*.ex"),
            {line, n} <- path |> File.read!() |> String.split("\n") |> Enum.with_index(1),
            line =~ "autonomous.toml" and line =~ @file_access,
            do: "#{path}:#{n}"

      assert hits == []
    end
  end

  describe "current/0" do
    setup do
      previous = Application.get_env(:autonomous, :declared_environment)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:autonomous, :declared_environment, previous),
          else: Application.delete_env(:autonomous, :declared_environment)
      end)
    end

    test "reads the app env" do
      Application.put_env(:autonomous, :declared_environment, Jason.encode!(@valid))
      assert {:ok, %DE{tag: "autonomous-target-x:0123456789abcdef"}} = DE.current()

      Application.put_env(:autonomous, :declared_environment, nil)
      assert DE.current() == {:error, "AUTONOMOUS_DECLARED_ENV is not set"}
    end
  end

  describe "registries (feature 060)" do
    alias Autonomous.DeclaredEnvironment.Registry

    test "absent decodes to an empty list" do
      assert {:ok, %DE{registries: []}} = parse(@valid)
    end

    test "valid entries decode in order, extra keys ignored" do
      doc =
        Map.put(@valid, "registries", [
          %{"name" => "b", "ecosystem" => "npm", "url" => "https://b/", "scope" => "@x"},
          %{"name" => "a", "ecosystem" => "pip", "url" => "https://a/"}
        ])

      assert {:ok,
              %DE{registries: [%Registry{name: "b", ecosystem: "npm"}, %Registry{name: "a"}]}} =
               parse(doc)
    end

    test "malformed registries are an error" do
      for bad <- [
            "x",
            %{},
            [1],
            [%{"name" => "a"}],
            [%{"name" => "a", "ecosystem" => 1, "url" => "u"}]
          ] do
        assert parse(Map.put(@valid, "registries", bad)) ==
                 {:error, "missing or malformed registries"}
      end
    end
  end
end
