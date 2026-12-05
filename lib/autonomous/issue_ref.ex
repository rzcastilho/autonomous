defmodule Autonomous.IssueRef do
  @moduledoc """
  Pure parsing of what an operator typed to name a GitHub issue (feature 051),
  and of the target repository's remote URL. No IO: matching the two is
  `same_repo?/2`; the network read is `Autonomous.IssueReader`.
  """

  @type repo :: %{host: String.t(), owner: String.t(), repo: String.t()}
  @type t :: {:number, pos_integer()} | {:url, repo(), pos_integer()}

  @number ~r/^\s*#?([1-9]\d{0,9})\s*$/
  @issue_url ~r"^\s*https?://([^/\s]+)/([^/\s]+)/([^/\s]+)/issues/([1-9]\d{0,9})/?(?:[?#]\S*)?\s*$"i
  @pull_url ~r"^\s*https?://[^/\s]+/[^/\s]+/[^/\s]+/pull/([1-9]\d{0,9})/?(?:[?#]\S*)?\s*$"i

  @doc "Parse an issue reference: `42`, `#42`, or an issue URL."
  @spec parse(term()) ::
          {:ok, t()} | {:error, {:malformed, String.t()} | {:pull_request, pos_integer()}}
  def parse(n) when is_integer(n), do: parse(Integer.to_string(n))

  def parse(input) when is_binary(input) do
    cond do
      m = Regex.run(@number, input) ->
        {:ok, {:number, String.to_integer(Enum.at(m, 1))}}

      m = Regex.run(@issue_url, input) ->
        [_, host, owner, repo, n] = m
        {:ok, {:url, %{host: host, owner: owner, repo: repo}, String.to_integer(n)}}

      m = Regex.run(@pull_url, input) ->
        {:error, {:pull_request, String.to_integer(Enum.at(m, 1))}}

      true ->
        {:error, {:malformed, input}}
    end
  end

  def parse(_other), do: {:error, {:malformed, ""}}

  @doc "Parse the URL of a git remote into host / owner / repo."
  @spec parse_remote(String.t()) :: {:ok, repo()} | {:error, {:unsupported_remote, String.t()}}
  def parse_remote(url) when is_binary(url) do
    trimmed = String.trim(url)

    case Regex.run(
           ~r"^(?:https?|ssh|git)://(?:[^@/\s]+@)?([^/:\s]+)(?::\d+)?/([^/\s]+)/([^/\s]+?)(?:\.git)?/?$",
           trimmed
         ) ||
           Regex.run(~r"^[^@/\s]+@([^:/\s]+):([^/\s]+)/([^/\s]+?)(?:\.git)?/?$", trimmed) do
      [_, host, owner, repo] -> {:ok, %{host: host, owner: owner, repo: repo}}
      _ -> {:error, {:unsupported_remote, trimmed}}
    end
  end

  @doc "True when both name the same repository (case, `.git` and `/` ignored)."
  @spec same_repo?(repo(), repo()) :: boolean()
  def same_repo?(a, b), do: normalize(a) == normalize(b)

  @doc "`host/owner/repo` for messages."
  @spec format_repo(repo()) :: String.t()
  def format_repo(%{host: h, owner: o, repo: r}), do: "#{h}/#{o}/#{r}"

  defp normalize(%{host: h, owner: o, repo: r}) do
    {String.downcase(h), String.downcase(o),
     r |> String.downcase() |> String.trim_trailing("/") |> String.replace_suffix(".git", "")}
  end
end
