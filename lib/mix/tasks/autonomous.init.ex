defmodule Mix.Tasks.Autonomous.Init do
  @shortdoc "Run the init session of `scripts/autonomous init` (container side)"

  @moduledoc """
  Dev entry of the `init-session` container (feature 061). Reads
  `AUTONOMOUS_INIT_STATE` and `AUTONOMOUS_INIT_ATTEMPT` (`1`, `2`, or `publish`:
  feature 062, the run that pushes the branch and opens the pull request, with no
  session) and delegates to `Autonomous.Init.Cli.main/0`.

  The application is **not** started (`app.config` loads configuration only):
  `Autonomous.Init.Runtime` starts just the session stack, so no store, endpoint
  or run record exists.
  """

  use Mix.Task

  @requirements ["app.config"]

  @impl Mix.Task
  def run(_argv), do: Autonomous.Init.Cli.main()
end
