defmodule Autonomous.Web.DeclaredEnvironmentViewTest do
  use ExUnit.Case, async: true

  alias Autonomous.DeclaredEnvironment, as: DE
  alias Autonomous.DeclaredEnvironment.Manager
  alias Autonomous.Web.DeclaredEnvironmentView, as: View

  @secret "ghp_supersecretvalue123"
  @pairs [{"GH_TOKEN", @secret}]

  defp env(managers, opts \\ []) do
    {:ok,
     %DE{
       tag: "autonomous-target-x:0123456789abcdef",
       packages: Keyword.get(opts, :packages, ["git", "curl"]),
       managers: managers,
       setup_count: Keyword.get(opts, :setup_count, 3)
     }}
  end

  test "rows keep the delivered order" do
    managers = [
      %Manager{
        name: "zeta",
        files: ["b", "a"],
        path: ["/z", "/a"],
        env: [{"Z", "1"}, {"A", "2"}]
      },
      %Manager{name: "alpha", files: ["x"]}
    ]

    assert {:rows, rows} = View.state(env(managers, packages: ["z", "a", "z"]), [])
    assert rows.packages == ["z", "a", "z"]
    assert Enum.map(rows.managers, & &1.name) == ["zeta", "alpha"]

    assert [%{files: ["b", "a"], path: ["/z", "/a"], env_labels: ["Z=1", "A=2"]}, _] =
             rows.managers

    assert rows.tag == "autonomous-target-x:0123456789abcdef"
  end

  test "a known credential value is masked, the name is not" do
    managers = [%Manager{name: "m", env: [{"TOKEN", "x" <> @secret}]}]

    assert {:rows, %{managers: [%{env_labels: [value_label]}]}} =
             View.state(env(managers), @pairs)

    refute value_label =~ @secret
    assert value_label =~ "TOKEN=x"
    assert value_label =~ "[masked:GH_TOKEN]"
  end

  test "the variable name is never masked" do
    managers = [%Manager{name: "m", env: [{@secret, "value-ok"}]}]

    assert {:rows, %{managers: [%{env_labels: ["#{@secret}=value-ok"]}]}} =
             View.state(env(managers), @pairs)
  end

  test "nothing_declared? is true only when files, path and env are all empty" do
    managers = [
      %Manager{name: "none"},
      %Manager{name: "files", files: ["f"]},
      %Manager{name: "path", path: ["/p"]},
      %Manager{name: "env", env: [{"A", "b"}]}
    ]

    assert {:rows, %{managers: rows}} = View.state(env(managers), [])
    assert Enum.map(rows, & &1.nothing_declared?) == [true, false, false, false]
  end

  test "empty packages and managers and setup_count 0 are preserved" do
    assert {:rows, %{packages: [], managers: [], setup_count: 0}} =
             View.state(env([], packages: [], setup_count: 0), [])
  end

  test "an error becomes unavailable with the reason and no rows" do
    assert View.state({:error, "missing version"}, @pairs) == {:unavailable, "missing version"}
  end

  describe "capabilities rows (feature 055)" do
    alias Autonomous.DeclaredEnvironment.Capabilities

    defp caps_state(caps) do
      {:ok, de} = env([])
      {:rows, rows} = View.state({:ok, %{de | capabilities: caps}}, [])
      rows.capabilities
    end

    test "only the ones on, in order web, desktop, android, docker" do
      all = %Capabilities{web: "1.49.1", desktop: true, android: true, docker: true}

      assert caps_state(all) == [
               %{name: "web", detail: "playwright 1.49.1"},
               %{name: "desktop", detail: nil},
               %{name: "android", detail: nil},
               %{name: "docker", detail: nil}
             ]

      assert caps_state(%Capabilities{docker: true}) == [%{name: "docker", detail: nil}]
      assert caps_state(%Capabilities{}) == []
    end
  end

  describe "registries rows (feature 060)" do
    alias Autonomous.DeclaredEnvironment.Registry

    test "empty by default; rows keep name, ecosystem and masked URL" do
      {:ok, de} = env([])
      assert {:rows, %{registries: []}} = View.state({:ok, de}, [])

      reg = %Registry{name: "npm1", ecosystem: "npm", url: "https://h/tok-secret-123/"}

      {:rows, rows} =
        View.state({:ok, %{de | registries: [reg]}}, [
          {"AUTONOMOUS_REGISTRY_TOKEN_NPM1", "tok-secret-123"}
        ])

      assert [%{name: "npm1", ecosystem: "npm", url: url}] = rows.registries
      refute url =~ "tok-secret-123"
      assert Map.keys(hd(rows.registries)) |> Enum.sort() == [:ecosystem, :name, :url]
    end
  end
end
