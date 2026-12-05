defmodule Autonomous.Web.IssueView do
  @moduledoc """
  Pure view row for the GitHub issue a run was started from (feature 051), shown
  on Run Detail.

  Takes a store feature summary (`issue` — the persisted link map, atom or
  string keys, or `nil`) and returns `nil` or a display row. A record written
  before 051 has no `issue`, so it renders nothing. The title is escaped by HEEx
  at render time; a `url` that is not `http(s)` is dropped so the row renders as
  plain text rather than a link.
  """

  alias Autonomous.Issue.Link

  @type row :: %{number: String.t(), title: String.t(), url: String.t() | nil}

  @spec row(map()) :: row() | nil
  def row(%{issue: issue}) when is_map(issue) do
    case Link.from_record(issue) do
      %Link{number: n} = link when is_integer(n) ->
        %{number: "##{n}", title: link.title || "", url: safe_url(link.url)}

      _ ->
        nil
    end
  end

  def row(_), do: nil

  defp safe_url("https://" <> _ = url), do: url
  defp safe_url("http://" <> _ = url), do: url
  defp safe_url(_), do: nil
end
