defmodule Autonomous.CapabilityNoteTest do
  use ExUnit.Case, async: true

  alias Autonomous.{Capability, CapabilityNote}
  alias Autonomous.DeclaredEnvironment.Capabilities

  @version "1.65.2"

  defp combinations do
    for web <- [nil, @version],
        desktop <- [false, true],
        android <- [false, true],
        docker <- [false, true] do
      %Capabilities{web: web, desktop: desktop, android: android, docker: docker}
    end
  end

  # One bullet per capability, its continuation lines joined to it.
  defp bullets(note) do
    ~r/^- `(web|desktop|android|docker)`: .*$/m
    |> Regex.scan(note)
    |> Map.new(fn [line, name] -> {String.to_existing_atom(name), line} end)
  end

  defp bullet_order(note) do
    for [_, name] <- Regex.scan(~r/^- `(web|desktop|android|docker)`: /m, note),
        do: String.to_existing_atom(name)
  end

  test "nil and all-off render nothing" do
    assert CapabilityNote.render(nil) == ""
    assert CapabilityNote.render(%Capabilities{}) == ""
  end

  test "all 16 combinations name exactly the capabilities on, in registry order" do
    assert length(combinations()) == 16

    for caps <- combinations() do
      note = CapabilityNote.render(caps)
      on = Capability.on(caps)

      assert note =~ "## Capabilities" == (on != []), inspect(caps)
      assert bullet_order(note) == on, inspect(caps)
    end
  end

  test "each bullet names every variable, value and PATH directory of its row" do
    all = %Capabilities{web: @version, desktop: true, android: true, docker: true}
    bullets = bullets(CapabilityNote.render(all))

    for row <- Capability.all() do
      bullet = Map.fetch!(bullets, row.name)

      for {name, value} <- row.variables do
        assert bullet =~ name
        assert bullet =~ value
      end

      for dir <- row.path_suffix, do: assert(bullet =~ dir)
    end
  end

  test "web carries the declared version, download-off statement and the key" do
    web = bullets(CapabilityNote.render(%Capabilities{web: @version}))[:web]
    assert web =~ @version
    assert web =~ "automatic browser download is off"
    assert web =~ "PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1"
    assert web =~ "image.capabilities.web.playwright"
  end

  test "desktop names DISPLAY and xvfb-run" do
    desktop = bullets(CapabilityNote.render(%Capabilities{desktop: true}))[:desktop]
    assert desktop =~ "DISPLAY"
    assert desktop =~ "xvfb-run"
  end

  test "docker only points to the engine note when one follows" do
    docker =
      bullets(CapabilityNote.render(%Capabilities{docker: true}, engine_note?: true))[:docker]

    assert docker =~ "container-engine note"

    for absent <- ~w(DOCKER_HOST compose buildx Bind-mount port reserved) do
      refute docker =~ absent
    end

    refute docker =~ "removed"
  end

  test "docker names DOCKER_HOST itself when no engine note follows" do
    docker = bullets(CapabilityNote.render(%Capabilities{docker: true}))[:docker]
    assert docker =~ "DOCKER_HOST"
    assert docker =~ "compose"
    assert docker =~ "buildx"
  end
end
