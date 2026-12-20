defmodule Autonomous.Prompts do
  @moduledoc """
  Versioned prompt packs, embedded from `priv/prompts/*.md` at compile time so
  they travel with the release and need no runtime `priv` path resolution.
  """

  alias Autonomous.{HarnessCatalog, PromptText}

  @prompts_dir Path.join([__DIR__, "..", "..", "priv", "prompts"])

  for name <-
        ~w(clarify plan analyze analyze_remediation converge describe headless_rule fixed_environment capabilities container_engine attachments attachments_specify attachments_clarify issue issue_specify init init_schema init_retry bug_assess bug_review bug_fix bug_test bug_evidence bug_test_markers bug_test_deferred bug_fix_tests bug_refix issue_bugfix fixed_environment_bugfix session_budget report_draft) do
    path = Path.join(@prompts_dir, "#{name}.md")
    @external_resource path
    contents = File.read!(path)
    def load(unquote(name)), do: unquote(contents)
  end

  def load(other), do: raise(ArgumentError, "no prompt pack: #{inspect(other)}")

  @doc """
  A pack rendered for harness `harness` (a catalog name; default: the built-in default):
  `{{tool:…}}`/`{{invoke:…}}` placeholders replaced from the description's `prompt_terms`
  (`PromptText`, feature 066). Equal to `load/1` for a pack with no placeholder.
  """
  @spec render(String.t(), String.t() | nil) :: String.t()
  def render(name, harness \\ nil) do
    d = HarnessCatalog.fetch!(harness || HarnessCatalog.default_name())
    name |> load() |> PromptText.render(d)
  end
end
