defmodule Autonomous.VolumesCase do
  @moduledoc """
  Case template for the volume rules and `scripts/target_file.py volumes` tests
  (features 041, 058).

  Hermetic: every test gets its own temp repo and `XDG_CONFIG_HOME`; Python runs
  isolated (`-I`) so nothing from the working directory is imported.
  """
  use ExUnit.CaseTemplate

  @target_script Path.expand("../../scripts/target_file.py", __DIR__)
  @library Path.expand("../../scripts/volumes.py", __DIR__)

  using do
    quote do
      import Autonomous.VolumesCase
    end
  end

  setup do
    base = Path.join(System.tmp_dir!(), "volumes_#{System.unique_integer([:positive])}")
    xdg = Path.join(base, "xdg")
    repo = Path.join(base, "repo")
    File.mkdir_p!(xdg)
    File.mkdir_p!(repo)
    on_exit(fn -> File.rm_rf!(base) end)
    {:ok, context(base, xdg, repo)}
  end

  @doc "The canonical instance context handed to the validator/planner."
  def context(base, xdg, repo) do
    %{
      repo: repo,
      state_root: "/home/autonomous/.autonomous",
      segment: "t-1a2b",
      uid: 1000,
      gid: 1000,
      image_env: %{},
      xdg: xdg,
      base: base
    }
  end

  @doc "Path of the target file in the context's repo."
  def target_file_path(%{repo: repo}), do: Path.join(repo, ".autonomous.toml")

  @doc """
  Writes `text` after `version = 1` as the repo's `.autonomous.toml` and returns its
  path. `text` may hold `[[volume]]` entries and any other table a test needs.
  """
  def write_target(ctx, text) do
    path = target_file_path(ctx)
    File.write!(path, "version = 1\n\n" <> text)
    path
  end

  @doc "Host declaration path (retired by feature 058) for the context's segment."
  def host_declaration_path(%{xdg: xdg, segment: segment}),
    do: Path.join([xdg, "autonomous", "targets", segment, "volumes.toml"])

  @doc "Creates the retired host `volumes.toml` (for refusal tests) and returns its path."
  def write_host_volumes(ctx, text \\ "") do
    path = host_declaration_path(ctx)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, text)
    path
  end

  @doc "Runs `scripts/target_file.py volumes <args>`; returns `{output, exit_status}`."
  def run_volumes(args, ctx) do
    System.cmd("python3", ["-I", @target_script, "volumes" | args],
      env: [{"XDG_CONFIG_HOME", ctx.xdg}],
      stderr_to_stdout: true
    )
  end

  @doc "Runs `scripts/target_file.py check --repo <repo>`; returns `{output, exit_status}`."
  def run_check(ctx) do
    System.cmd("python3", ["-I", @target_script, "check", "--repo", ctx.repo],
      stderr_to_stdout: true
    )
  end

  @doc "Runs the `volumes.py` module as a script (it is a library)."
  def run_library_script do
    System.cmd("python3", ["-I", @library], stderr_to_stdout: true)
  end

  @doc """
  Calls `volumes.validate(entries, ctx)` in isolated Python. `entries` is a list of
  maps (decoded TOML entries); `extra` is merged over the context. Returns a list of
  `[key, reason]` pairs.
  """
  def validate_entries(entries, ctx, extra \\ %{}) do
    code = """
    import importlib.util, json, sys
    spec = importlib.util.spec_from_file_location("volumes", sys.argv[1])
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    entries, ctx = json.loads(sys.argv[2]), json.loads(sys.argv[3])
    ctx["manager_paths"] = [tuple(p) for p in ctx.get("manager_paths", [])]
    print(json.dumps([list(v) for v in m.validate(entries, ctx)]))
    """

    ctx_json =
      ctx
      |> Map.take([:repo, :state_root])
      |> Map.merge(extra)
      |> Jason.encode!()

    {out, 0} =
      System.cmd(
        "python3",
        ["-I", "-c", code, @library, Jason.encode!(entries), ctx_json],
        stderr_to_stdout: true
      )

    out |> String.trim() |> Jason.decode!()
  end
end
