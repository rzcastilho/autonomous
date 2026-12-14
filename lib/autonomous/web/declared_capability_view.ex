defmodule Autonomous.Web.DeclaredCapabilityView do
  @moduledoc """
  The declared-capability annotation of a missing-dependency escalation (feature 067), as
  the console shows it. Pure; reads only the saved reason term (FR-009a).
  """

  alias Autonomous.Report

  @doc "One item per annotated name, `[]` for every other reason."
  @spec items(term()) :: [%{name: String.t(), key: String.t()}]
  def items({:needs_human, {:missing_dependencies, _, [declared_capabilities: pairs]}}),
    do: Enum.map(pairs, fn {name, cap} -> %{name: name, key: "image.capabilities.#{cap}"} end)

  def items(_reason), do: []

  @doc """
  The reason line of an annotated escalation without the annotation, `nil` for every other
  reason (the caller renders those as it already does).
  """
  @spec reason_line(term()) :: String.t() | nil
  def reason_line({:needs_human, {:missing_dependencies, names, [declared_capabilities: _]}}),
    do: Report.format_reason({:needs_human, {:missing_dependencies, names}})

  def reason_line(_reason), do: nil
end
