defmodule Autonomous.PromptText do
  @moduledoc """
  Pure rendering of a prompt file for one harness (feature 066, `research.md` R7).

  A prompt that names a tool or a skill invocation writes a placeholder instead —
  `{{tool:Bash}}`, `{{invoke:analyze}}` — and `render/2` substitutes the text of the harness's
  description (`prompt_terms`). For Claude Code the terms are today's words, so the rendered
  bytes equal the 065 prompt (golden test over every prompt file). A placeholder the
  description does not define is an error, never passed through: a session must not be told to
  use a tool its harness does not have.

  Other `{{NAME}}` markers (`{{LIST}}`, `{{FORK}}`, …) are the callers' own and are left alone.
  """

  alias Autonomous.HarnessDescription

  @placeholder ~r/\{\{((?:tool|invoke):[A-Za-z0-9_.*-]+)\}\}/

  @doc "Substitute every `{{tool:…}}` / `{{invoke:…}}` placeholder of `text`. Raises `ArgumentError` on an unknown one."
  @spec render(String.t(), HarnessDescription.t()) :: String.t()
  def render(text, %HarnessDescription{prompt_terms: terms, name: name}) when is_binary(text) do
    Regex.replace(@placeholder, text, fn _whole, key ->
      case Map.fetch(terms, key) do
        {:ok, term} ->
          term

        :error ->
          raise ArgumentError, "prompt placeholder {{#{key}}} is not defined by harness #{name}"
      end
    end)
  end

  @doc "The placeholder keys (`tool:Read`, `invoke:analyze`, …) a text uses, in order, with repeats."
  @spec placeholders(String.t()) :: [String.t()]
  def placeholders(text) when is_binary(text),
    do: @placeholder |> Regex.scan(text) |> Enum.map(fn [_whole, key] -> key end)
end
