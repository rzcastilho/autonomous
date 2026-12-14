defmodule Autonomous.DeclaredEnvFixture do
  @moduledoc """
  Sets the boot-captured declared environment (`:declared_environment`) for one test and
  restores it as found. Callers must be `async: false`.
  """

  @doc "Declare the capabilities the image was built with, e.g. `declare(web: \"1.65.2\")`."
  def declare(capabilities \\ []) do
    found = Application.fetch_env(:autonomous, :declared_environment)

    ExUnit.Callbacks.on_exit(fn ->
      case found do
        {:ok, value} -> Application.put_env(:autonomous, :declared_environment, value)
        :error -> Application.delete_env(:autonomous, :declared_environment)
      end
    end)

    caps = %{"web" => nil, "desktop" => false, "android" => false, "docker" => false}
    caps = Enum.into(capabilities, caps, fn {k, v} -> {Atom.to_string(k), v} end)

    doc = %{
      "version" => 1,
      "tag" => "t",
      "apt" => [],
      "managers" => [],
      "setup_count" => 0,
      "capabilities" => caps
    }

    Application.put_env(:autonomous, :declared_environment, Jason.encode!(doc))
  end
end
