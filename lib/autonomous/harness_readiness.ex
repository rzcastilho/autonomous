defmodule Autonomous.HarnessReadiness do
  @moduledoc """
  Is a routed harness usable *before* a run starts (feature 066, FR-008, research R10)?

  Edge module. Two checks, neither of which sends a prompt:

    1. the provider CLI is installed and compatible (`Harness.status/1`);
    2. at least one of the description's credential variables is set and non-empty, or one of its
       login files exists under the home directory.

  the harness library reports `authenticated: :unknown` for a cached login, so the orchestrator's own
  environment and file check is what can refuse. Inside the container the login is the mounted
  `~/.claude` (feature 034) and the CLI is installed by the image, so both answers are
  authoritative; on a host the credential may live only in an OS keychain, which a file check
  cannot see, so a host (non-container) run logs a warning for either problem instead of
  refusing.

  Seams (`opts`): `:env` (a map, default the OS environment), `:home`, `:status` (a one-argument
  function returning what `Harness.status/1` returns), `:enforce?` (default: running in the
  container).
  """

  require Logger

  alias Autonomous.{ContainerGuard, Harness, HarnessCatalog, HarnessDescription}

  @type problem ::
          {:harness_credentials_missing, String.t(), [String.t()]}
          | {:harness_not_installed, String.t(), term()}

  @doc "`:ok` or a list-free problem tuple for the harness named `name`."
  @spec check(String.t(), keyword()) :: :ok | {:error, problem()}
  def check(name, opts \\ []) when is_binary(name) do
    d = HarnessCatalog.fetch!(name)
    enforce? = Keyword.get_lazy(opts, :enforce?, &ContainerGuard.containerized?/0)

    case {installed(d, opts), credentials(d, opts)} do
      {:ok, :ok} -> :ok
      {{:error, _} = error, _} -> soften(error, enforce?)
      {:ok, {:error, _} = error} -> soften(error, enforce?)
    end
  end

  @doc "Check every harness in `names`; every problem is returned (one per harness)."
  @spec check_all([String.t()], keyword()) :: :ok | {:error, [problem()]}
  def check_all(names, opts \\ []) do
    case Enum.flat_map(names, fn name ->
           case check(name, opts) do
             :ok -> []
             {:error, problem} -> [problem]
           end
         end) do
      [] -> :ok
      problems -> {:error, problems}
    end
  end

  # ---- installed + compatible ----------------------------------------------

  defp installed(d, opts) do
    status = Keyword.get(opts, :status, &Harness.status/1)

    case status.(d.name) do
      {:ok, %{installed: true, compatible: true}} ->
        :ok

      {:ok, %{error: error}} when not is_nil(error) ->
        {:error, {:harness_not_installed, d.name, error}}

      {:ok, _} ->
        {:error, {:harness_not_installed, d.name, :incompatible}}

      {:error, reason} ->
        {:error, {:harness_not_installed, d.name, reason}}
    end
  end

  # ---- credentials ---------------------------------------------------------

  defp credentials(%HarnessDescription{credentials: c} = d, opts) do
    env = Keyword.get_lazy(opts, :env, &System.get_env/0)
    home = Keyword.get_lazy(opts, :home, fn -> System.user_home() || "" end)

    cond do
      Enum.any?(c.env, &(String.trim(Map.get(env, &1, "")) != "")) -> :ok
      Enum.any?(c.login_files, &File.regular?(Path.join(home, &1))) -> :ok
      true -> {:error, {:harness_credentials_missing, d.name, c.env ++ c.login_files}}
    end
  end

  # Outside the container the CLI may be installed elsewhere and a keychain login is invisible
  # to a file check: warn, do not refuse (R10). Inside it the answer is authoritative.
  defp soften(error, true), do: error

  defp soften({:error, problem}, false) do
    Logger.warning("harness readiness not enforced outside the container: #{inspect(problem)}")
    :ok
  end
end
