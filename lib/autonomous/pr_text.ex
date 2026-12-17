defmodule Autonomous.PrText do
  @moduledoc """
  Pure composition of a feature's pull request title and body. The facade
  gathers the store-backed inputs (`context`) and calls `build/3`.

  `context` keys: `:advanced` (what `Remediation.pr_note/1` takes), `:description`
  (`%{pr_title:, pr_body:}` recorded on `:done`, or `nil`) and `:spec_label`
  (zero-padded spec number, or `"not allocated"`), `:environment_note` (string from
  `EnvironmentChange.pr_note/2`, default `""`) and `:harness_note` (string from
  `HarnessNote.pr_note/1`, default `""`: empty unless an attempt ran on a harness other than
  the default, feature 066) and `:bugfix_note` (`BugfixNote.pr_note/1`, default `""`, 070).
  Notes are appended in the order `Remediation` · `Attachments` · environment · harnesses ·
  bug fix · `Issue`, so `Closes #N` stays last.
  """

  alias Autonomous.{Attachments, Feature, Issue, Remediation}

  @type context :: %{
          optional(:advanced) => term(),
          optional(:description) => map() | nil,
          optional(:environment_note) => String.t(),
          optional(:harness_note) => String.t(),
          optional(:bugfix_note) => String.t(),
          optional(:spec_label) => String.t()
        }

  @spec build(Feature.t(), String.t(), context()) :: {String.t(), String.t()}
  def build(%Feature{} = feature, base, context) do
    note =
      Remediation.pr_note(Map.get(context, :advanced)) <>
        Attachments.pr_note(feature) <>
        Map.get(context, :environment_note, "") <>
        Map.get(context, :harness_note, "") <>
        Map.get(context, :bugfix_note, "") <>
        Issue.pr_note(feature.issue, base)

    case Map.get(context, :description) do
      %{pr_title: t, pr_body: b} when t not in [nil, ""] and b not in [nil, ""] ->
        {t, b <> note}

      _ ->
        label = Map.get(context, :spec_label, "not allocated")

        {"feat(#{feature.id}-#{feature.slug}): autonomous build",
         "Autonomous build of feature #{feature.id} (#{feature.slug}) by " <>
           "autonomous.\n\nnumber: #{feature.id}\nspec_number: #{label}\n\n" <>
           "Stacked on `#{base}`." <> note}
    end
  end
end
