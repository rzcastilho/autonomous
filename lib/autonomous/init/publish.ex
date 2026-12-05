defmodule Autonomous.Init.Publish do
  @moduledoc """
  The publish step of `init` (feature 062, `contracts/init-publish.md`): the third
  `init-session` container run (`AUTONOMOUS_INIT_ATTEMPT=publish`). No session runs
  here and neither `Init.Runtime` nor `jido_harness` is started (FR-015): the step masks
  the pull request body, pushes `autonomous-init` with a plain non-force push
  (`Worktree.push_new/3`), opens one pull request (`PullRequest.open/3`) and records
  `publish.json`. No retry, no force.

  Returns the exit code of the container: `0` published, `91` publish failed (branch and
  worktree are kept by the wrapper). Every human line goes to stderr with the
  `autonomous: ` prefix; failures print through `PublishOutcome.describe/1`.

  Test seam: `:gh` option / `:init_gh` app env, a runner `(args, opts) -> {output, exit}`.
  """

  alias Autonomous.{Config, CredentialMask, PublishOutcome, PullRequest, Worktree}
  alias Autonomous.Init.Files

  @title "chore: add .autonomous.toml (scripts/autonomous init)"

  @doc "The pull request title."
  @spec title() :: String.t()
  def title, do: @title

  @doc """
  Publish the committed branch. Input: `%{state_dir: dir}`; options `:gh`.
  """
  @spec run(map(), keyword()) :: 0 | 91
  def run(%{state_dir: state_dir}, opts \\ []) do
    gh = Keyword.get(opts, :gh) || Application.get_env(:autonomous, :init_gh)

    with {:ok, prepare} <- read_prepare(state_dir),
         {:ok, body} <- read_body(state_dir) do
      masked = mask(body)

      case write_body(state_dir, masked) do
        :ok -> publish(prepare, masked, state_dir, gh)
        {:error, reason} -> input_failure(state_dir, prepare, reason)
      end
    else
      {:error, reason} -> input_failure(state_dir, %{}, reason)
    end
  end

  # push, then the pull request; a failure of either ends the step (FR-011).
  defp publish(prepare, body, state_dir, gh) do
    %{"repo" => repo, "remote" => remote, "base" => base, "branch" => branch} = prepare

    case Worktree.push_new(repo, remote, branch) do
      :ok ->
        spec = %{head: branch, base: base, title: @title, body: body}

        case PullRequest.open(repo, spec, gh: gh) do
          {:ok, out} ->
            url = url(out)
            record(state_dir, prepare, "published", true, url, nil)
            0

          {:error, {:gh_failed, code, output}} ->
            fail(
              state_dir,
              prepare,
              "pr_failed",
              true,
              {:publish_failed, :pr_failed,
               %{branch: branch, base: base, exit: code, output: mask(output)}}
            )
        end

      {:error, output} ->
        fail(
          state_dir,
          prepare,
          "push_failed",
          false,
          {:publish_failed, :push_failed, %{branch: branch, remote: remote, output: mask(output)}}
        )
    end
  end

  # Missing or unreadable inputs end as a push failure with `pushed: false` (contract step 1).
  defp input_failure(state_dir, prepare, reason) do
    prepare =
      Map.merge(
        %{
          "remote" => Config.pr_remote(),
          "base" => Config.pr_base(),
          "branch" => "autonomous-init"
        },
        prepare
      )

    fail(
      state_dir,
      prepare,
      "push_failed",
      false,
      {:publish_failed, :push_failed,
       %{
         branch: prepare["branch"],
         remote: prepare["remote"],
         output: mask("cannot read the publish inputs: #{inspect(reason)}")
       }}
    )
  end

  defp fail(state_dir, prepare, status, pushed?, reason) do
    text = PublishOutcome.describe(reason)
    IO.puts(:stderr, "autonomous: " <> text)
    record(state_dir, prepare, status, pushed?, nil, text)
    91
  end

  defp record(state_dir, prepare, status, pushed?, url, failure) do
    doc = %{
      "version" => 1,
      "status" => status,
      "branch" => prepare["branch"],
      "remote" => prepare["remote"],
      "base" => prepare["base"],
      "pushed" => pushed?,
      "url" => url,
      "failure" => failure
    }

    case Files.write_json(Path.join(state_dir, "publish.json"), doc) do
      :ok ->
        :ok

      {:error, reason} ->
        IO.puts(:stderr, "autonomous: could not write publish.json: #{inspect(reason)}")
    end
  end

  defp read_prepare(state_dir), do: Files.read_json(Path.join(state_dir, "prepare.json"))

  defp read_body(state_dir) do
    case File.read(Path.join(state_dir, "pr-body.md")) do
      {:ok, body} -> {:ok, body}
      {:error, reason} -> {:error, {"pr-body.md", reason}}
    end
  end

  # Atomic replace, owner-only.
  defp write_body(state_dir, body) do
    path = Path.join(state_dir, "pr-body.md")
    tmp = path <> ".tmp"

    with :ok <- File.write(tmp, body),
         :ok <- File.chmod(tmp, 0o600),
         :ok <- File.rename(tmp, path) do
      :ok
    else
      {:error, posix} ->
        _ = File.rm(tmp)
        {:error, {path, posix}}
    end
  end

  defp mask(text), do: CredentialMask.mask(text, CredentialMask.pairs())

  # `gh pr create` prints the URL last; warnings (stderr is merged) may precede it.
  defp url(out) do
    out |> String.split("\n", trim: true) |> List.last() |> String.trim()
  end
end
