defmodule Autonomous.Init.Cli do
  @moduledoc """
  Entry point of the `init-session` container (feature 061,
  `contracts/init-session.md`).

  Reads `AUTONOMOUS_INIT_STATE` and `AUTONOMOUS_INIT_ATTEMPT`, starts only the
  session stack (`Autonomous.Init.Runtime`: never the `:autonomous`
  application, the store or the endpoint), runs preparation and the session,
  and halts with the exit code of the contract: 0 session ok, 86/87/88/90/92 prepare
  refusals, 89 session failed or prepare failure, 2 bad input. Every human line
  goes to stderr with the `autonomous: ` prefix; stdout is unused.

  Attempt `publish` (feature 062) is the third run: it starts no session runtime
  (`Init.Runtime`, `jido_harness`) and hands over to `Init.Publish` (0 published, 91 failed).
  """

  alias Autonomous.{
    Config,
    ContainerGuard,
    HarnessCatalog,
    HarnessDescription,
    Instance,
    Report
  }

  alias Autonomous.Init.{Files, Prepare, Publish, Runtime, Session}

  @spec main() :: no_return()
  def main do
    ContainerGuard.check!()

    with {:ok, input} <- read_input() do
      # The publish run starts no session stack: no session can run there (FR-015).
      if input.attempt != :publish do
        {:ok, _} = Runtime.boot()
      end

      System.halt(run(input))
    else
      {:error, message} ->
        say(message)
        System.halt(2)
    end
  end

  @doc false
  @spec read_input(map()) :: {:ok, map()} | {:error, String.t()}
  def read_input(env \\ System.get_env()) do
    identity = Instance.current()

    with {:ok, state_dir} <- state_dir(env["AUTONOMOUS_INIT_STATE"], identity),
         {:ok, attempt} <- attempt(env["AUTONOMOUS_INIT_ATTEMPT"]),
         {:ok, harness} <- harness(env["AUTONOMOUS_INIT_HARNESS"]),
         {:ok, model} <- model(env["AUTONOMOUS_INIT_MODEL"], harness) do
      {:ok,
       %{
         repo: identity.repo,
         segment: identity.segment,
         state_dir: state_dir,
         attempt: attempt,
         autonomous_root: Config.autonomous_root(),
         harness: harness,
         model: model
       }}
    end
  end

  # 066 (contracts/init-harness-options.md): the wrapper validated both on the host; they are
  # re-checked here against the catalog this container runs. Unset = the built-in default
  # harness and that harness's `init` model (nothing is passed down).
  defp harness(nil), do: {:ok, nil}

  defp harness(name) do
    case HarnessCatalog.fetch(name) do
      {:ok, _} ->
        {:ok, name}

      :error ->
        {:error,
         "AUTONOMOUS_INIT_HARNESS #{name} is not one of #{Enum.join(HarnessCatalog.names(), ", ")}"}
    end
  end

  defp model(nil, _harness), do: {:ok, nil}

  defp model(model, harness) do
    d = HarnessCatalog.fetch!(harness || HarnessCatalog.default_name())

    if HarnessDescription.accepts_model?(d, model),
      do: {:ok, model},
      else:
        {:error,
         "AUTONOMOUS_INIT_MODEL #{model} is not accepted by harness #{d.name} (#{HarnessDescription.model_rule(d)})"}
  end

  defp state_dir(nil, _), do: {:error, "AUTONOMOUS_INIT_STATE is not set"}

  defp state_dir(dir, identity) do
    parent = Path.join([Config.autonomous_root(), "init", identity.segment])

    cond do
      Path.type(dir) != :absolute -> {:error, "AUTONOMOUS_INIT_STATE must be an absolute path"}
      not File.dir?(dir) -> {:error, "AUTONOMOUS_INIT_STATE #{dir} is not a directory"}
      Path.dirname(dir) != parent -> {:error, "AUTONOMOUS_INIT_STATE must be inside #{parent}"}
      true -> {:ok, dir}
    end
  end

  defp attempt(value) when value in ["1", "2"], do: {:ok, String.to_integer(value)}
  defp attempt("publish"), do: {:ok, :publish}
  defp attempt(_), do: {:error, "AUTONOMOUS_INIT_ATTEMPT must be 1, 2 or publish"}

  @doc false
  @spec run(map()) :: 0 | 2 | 86 | 87 | 88 | 89 | 90 | 91 | 92 | 93
  def run(%{attempt: :publish, state_dir: state_dir}),
    do: Publish.run(%{state_dir: state_dir})

  def run(%{attempt: 1} = input) do
    case Prepare.run(Map.take(input, [:repo, :segment, :state_dir, :autonomous_root, :harness])) do
      {:ok, prepare} ->
        case Session.run(
               prepare,
               1,
               [state_dir: input.state_dir, autonomous_root: input.autonomous_root] ++
                 harness_opts(input)
             ) do
          {:ok, _record} -> 0
          {:failed, _record} -> 89
          {:error, reason} -> refuse(reason)
        end

      {:error, reason} ->
        refuse(reason)
    end
  end

  # Attempt 2 (contracts/init-session.md): no prepare rerun. It reads the record attempt 1
  # wrote and the feedback the host built from the first failing check.
  def run(%{attempt: 2, state_dir: state_dir, autonomous_root: root} = input) do
    with {:ok, prepare} <- Files.read_json(Path.join(state_dir, "prepare.json")),
         {:ok, feedback} <- File.read(Path.join(state_dir, "attempt-1.feedback.txt")) do
      case Session.run(
             prepare,
             2,
             [
               state_dir: state_dir,
               autonomous_root: root,
               fork: prepare["fork"],
               feedback: feedback
             ] ++ harness_opts(input)
           ) do
        {:ok, _record} -> 0
        {:failed, _record} -> 89
        {:error, reason} -> refuse(reason)
      end
    else
      {:error, reason} ->
        say("could not read the attempt 1 state in #{state_dir}: #{inspect(reason)}")
        89
    end
  end

  # `:harness` / `:model` reach the session request only when the operator chose them.
  defp harness_opts(input) do
    for key <- [:harness, :model], value = Map.get(input, key), value != nil, do: {key, value}
  end

  defp refuse(reason) do
    # Multi-line reasons (one line per credential problem, per open pull request) prefix each line.
    reason |> Report.format_reason() |> String.split("\n") |> Enum.each(&say/1)
    exit_code(reason)
  end

  @doc false
  def __exit_code__(reason), do: exit_code(reason)

  defp exit_code({:init_publish_credential, _}), do: 90
  defp exit_code({:init_harness_unready, _}), do: 93
  defp exit_code({:init_pr_open, _}), do: 92
  defp exit_code({:init_lookup_failed, _, _, _}), do: 88
  defp exit_code({:init_fetch_failed, _, _}), do: 88
  defp exit_code({:init_base_missing, _}), do: 88
  defp exit_code({:init_file_exists, _}), do: 86
  defp exit_code({:init_leftover, _, _}), do: 87
  defp exit_code(_), do: 89

  defp say(line), do: IO.puts(:stderr, "autonomous: " <> line)
end
