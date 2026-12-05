defmodule Autonomous.Web.ConfigLiveDeclaredEnvTest do
  # Mutates app env (:declared_environment).
  use Autonomous.StoreCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint Autonomous.Web.Endpoint

  setup do
    prior = Application.get_env(:autonomous, :declared_environment)

    on_exit(fn ->
      if prior,
        do: Application.put_env(:autonomous, :declared_environment, prior),
        else: Application.delete_env(:autonomous, :declared_environment)
    end)

    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end

  defp declare(doc) when is_map(doc), do: declare(Jason.encode!(doc))
  defp declare(raw), do: Application.put_env(:autonomous, :declared_environment, raw)

  defp doc(overrides \\ %{}) do
    Map.merge(
      %{
        "version" => 1,
        "tag" => "autonomous-target-x:0123456789abcdef",
        "apt" => ["libpq-dev", "pkg-config"],
        "managers" => [
          %{
            "name" => "mise",
            "files" => ["mise.toml"],
            "path" => ["/opt/mise/shims"],
            "env" => [["MISE_DATA_DIR", "/opt/mise"]]
          }
        ],
        "setup_count" => 2
      },
      overrides
    )
  end

  test "shows tag, packages, manager, files, path, variables and setup count", %{conn: conn} do
    declare(doc())
    {:ok, view, html} = live(conn, "/config")

    assert has_element?(view, ~s([data-declared-env="available"]))
    assert has_element?(view, "[data-declared-env-tag]", "autonomous-target-x:0123456789abcdef")
    assert has_element?(view, "[data-declared-env-packages]", "libpq-dev")
    assert has_element?(view, "[data-declared-env-packages]", "pkg-config")
    assert has_element?(view, "[data-declared-env-setup]", "2")
    assert has_element?(view, ~s(tr[data-declared-env-manager="mise"]), "mise.toml")
    assert html =~ "/opt/mise/shims"
    assert html =~ "MISE_DATA_DIR=/opt/mise"
    assert html =~ "as built at start"
  end

  test "setup commands are never rendered", %{conn: conn} do
    declare(doc(%{"setup" => ["corepack enable"], "install" => ["curl x | sh"]}))
    {:ok, _view, html} = live(conn, "/config")
    refute html =~ "corepack"
    refute html =~ "curl x"
  end

  test "a version = 1 only file shows the tag and empty notes", %{conn: conn} do
    declare(doc(%{"apt" => [], "managers" => [], "setup_count" => 0}))
    {:ok, view, _html} = live(conn, "/config")

    assert has_element?(view, "[data-declared-env-tag]")
    assert has_element?(view, "[data-declared-env-packages]", "no packages declared")
    assert has_element?(view, "[data-declared-env-managers-none]", "no managers declared")
    assert has_element?(view, "[data-declared-env-setup]", "0")
    refute has_element?(view, "[data-declared-env-manager]")
  end

  test "a manager with nothing declared says so", %{conn: conn} do
    declare(doc(%{"managers" => [%{"name" => "bare"}]}))
    {:ok, view, _html} = live(conn, "/config")

    assert has_element?(
             view,
             ~s(tr[data-declared-env-manager="bare"]),
             "no files, path or variables declared"
           )
  end

  describe "capabilities (feature 055)" do
    test "web and docker on: both listed with the Playwright version, nothing else", %{conn: conn} do
      declare(
        doc(%{
          "capabilities" => %{
            "web" => "1.49.1",
            "desktop" => false,
            "android" => false,
            "docker" => true
          }
        })
      )

      {:ok, view, _html} = live(conn, "/config")

      assert has_element?(view, "dd[data-declared-env-capabilities]")
      refute has_element?(view, "[data-declared-env-capabilities-none]")

      assert has_element?(
               view,
               ~s(div[data-declared-env-capability="web"]),
               " playwright "
             )

      assert has_element?(
               view,
               ~s(div[data-declared-env-capability="web"] span.config-instance-id),
               "1.49.1"
             )

      assert has_element?(view, ~s(div[data-declared-env-capability="docker"]), "docker")
      refute has_element?(view, ~s([data-declared-env-capability="desktop"]))
      refute has_element?(view, ~s([data-declared-env-capability="android"]))
    end

    test "none on says so", %{conn: conn} do
      declare(
        doc(%{
          "capabilities" => %{
            "web" => nil,
            "desktop" => false,
            "android" => false,
            "docker" => false
          }
        })
      )

      {:ok, view, _html} = live(conn, "/config")

      assert has_element?(
               view,
               "dd[data-declared-env-capabilities-none]",
               "no capabilities declared"
             )

      refute has_element?(view, "[data-declared-env-capability]")
    end

    test "pre-055 data shows the none line and the rest of the group unchanged", %{conn: conn} do
      declare(doc())
      {:ok, view, _html} = live(conn, "/config")

      assert has_element?(
               view,
               "dd[data-declared-env-capabilities-none]",
               "no capabilities declared"
             )

      assert has_element?(view, "[data-declared-env-tag]", "autonomous-target-x:0123456789abcdef")
      assert has_element?(view, ~s(tr[data-declared-env-manager="mise"]))
    end

    test "the unavailable branch has no capabilities row", %{conn: conn} do
      declare(nil)
      {:ok, view, _html} = live(conn, "/config")
      refute has_element?(view, "[data-declared-env-capabilities]")
      assert has_element?(view, "[data-declared-env-unavailable]")
    end
  end

  test "the group is read-only", %{conn: conn} do
    declare(doc())
    {:ok, view, _html} = live(conn, "/config")

    group = view |> element("[data-declared-env]") |> render()
    refute group =~ "phx-"
    refute group =~ ~r/<(input|select|textarea|button|form)[\s>]/
  end

  test "other groups render identically with the group present or unavailable", %{conn: conn} do
    declare(doc())
    {:ok, _v1, with_group} = live(conn, "/config")
    declare(nil)
    {:ok, _v2, without} = live(conn, "/config")

    # The page shell carries per-mount tokens and a clock; compare the form only.
    strip = fn html ->
      [form] = Regex.run(~r/<form id="config-form".*?<\/form>/s, html)
      Regex.replace(~r/<fieldset[^>]*data-declared-env.*?<\/fieldset>/s, form, "")
    end

    assert strip.(with_group) == strip.(without)
  end

  describe "unavailable (US2)" do
    for {label, raw, reason} <- [
          {"unset", nil, "AUTONOMOUS_DECLARED_ENV is not set"},
          {"malformed JSON", "{not json", nil},
          {"unknown version", ~s({"version":2}), "unsupported version 2"},
          {"missing tag", ~s({"version":1,"apt":[],"managers":[],"setup_count":0}), nil}
        ] do
      test "#{label} renders unavailable and the console still loads", %{conn: conn} do
        declare(unquote(raw))
        {:ok, view, html} = live(conn, "/config")

        assert has_element?(view, ~s([data-declared-env="unavailable"]))
        assert has_element?(view, "[data-declared-env-unavailable]")

        case unquote(reason) do
          nil -> :ok
          reason -> assert has_element?(view, "[data-declared-env-unavailable]", reason)
        end

        refute has_element?(view, "[data-declared-env-manager]")
        refute has_element?(view, "[data-declared-env-packages]")
        refute html =~ "data-declared-env-tag"

        assert {:ok, _other, _html} = live(conn, "/")
      end
    end
  end

  describe "fixed at mount (US3)" do
    test "app env changes and page refresh paths leave the group unchanged", %{conn: conn} do
      declare(doc())
      {:ok, view, _html} = live(conn, "/config")
      before = view |> element("[data-declared-env]") |> render()

      declare(doc(%{"tag" => "autonomous-target-x:ffffffffffffffff"}))
      render_change(view, "edit", %{})
      render_click(view, "reset", %{})

      assert view |> element("[data-declared-env]") |> render() == before

      {:ok, fresh, _html} = live(conn, "/config")
      assert has_element?(fresh, "[data-declared-env-tag]", "ffffffffffffffff")
    end
  end

  describe "registries (feature 060)" do
    test "one row per registry, no token or variable on the page", %{conn: conn} do
      declare(
        doc(%{
          "registries" => [
            %{
              "name" => "internal-npm",
              "ecosystem" => "npm",
              "url" => "https://npm.example.internal/"
            },
            %{"name" => "pypi2", "ecosystem" => "pip", "url" => "https://pip.example.internal/"}
          ]
        })
      )

      {:ok, view, html} = live(conn, "/config")

      assert has_element?(view, "dd[data-declared-env-registries]")
      refute has_element?(view, "[data-declared-env-registries-none]")
      assert has_element?(view, ~s(div[data-declared-env-registry="internal-npm"]), "npm")

      assert has_element?(
               view,
               ~s(div[data-declared-env-registry="internal-npm"]),
               "https://npm.example.internal/"
             )

      assert has_element?(view, ~s(div[data-declared-env-registry="pypi2"]), "pip")
      refute html =~ "AUTONOMOUS_REGISTRY_TOKEN"
    end

    test "none declared says so", %{conn: conn} do
      declare(doc())
      {:ok, view, _html} = live(conn, "/config")

      assert has_element?(view, "dd[data-declared-env-registries-none]", "no registries declared")
    end

    test "the unavailable branch has no registries row", %{conn: conn} do
      declare("not json")
      {:ok, view, _html} = live(conn, "/config")
      refute has_element?(view, "[data-declared-env-registries]")
    end
  end
end
