defmodule Autonomous.CredentialMask do
  @moduledoc """
  Masks exact credential values in conversation entries (feature 040, R9).

  The owned list is explicit (`names/0`). `pairs/1` reads the environment once
  at the edge; `mask/2` is pure — it replaces every exact occurrence of each
  value with `[masked:NAME]`, longest value first, recursively over every string
  (map keys and values, list elements, tuple elements) of the term. Applied by the recorder only, never to the
  request, so the agent is unaffected.
  """

  alias Autonomous.{HarnessCatalog, PublishAuth, RegistryTokens}

  @publish_names ~w(GH_TOKEN GITHUB_TOKEN)
  @min_length 8

  @type pairs :: [{name :: String.t(), value :: String.t()}]

  @doc """
  Names of the environment variables whose values are masked: the credential variables of every
  harness description (feature 066) plus the publishing tokens.
  """
  @spec names() :: [String.t()]
  def names do
    harness = for d <- HarnessCatalog.all(), name <- d.credentials.env, do: name
    Enum.uniq(harness ++ @publish_names)
  end

  @doc """
  `{name, value}` pairs for the set variables whose value is at least
  #{@min_length} characters, longest value first. With no argument the pairs
  are the environment (`System.get_env/1`), `PublishAuth.mask_pairs/0` — the
  publishing tokens captured at boot are no longer in the environment
  (feature 048), and the host `gh` login token is masked under `GH_CONFIG_DIR` —
  and the registry tokens (feature 060): every `AUTONOMOUS_REGISTRY_TOKEN_*`
  variable of the environment, which sessions inherit, masked under its own name.
  An explicit `env_fun` reads only that function.
  """
  @spec pairs((String.t() -> String.t() | nil) | nil) :: pairs()
  def pairs(env_fun \\ nil)

  def pairs(nil) do
    collect(
      Enum.map(names(), &{&1, System.get_env(&1)}) ++
        PublishAuth.mask_pairs() ++ RegistryTokens.pairs(System.get_env())
    )
  end

  def pairs(env_fun), do: collect(Enum.map(names(), &{&1, env_fun.(&1)}))

  defp collect(candidates) do
    candidates
    |> Enum.filter(fn {_n, v} -> is_binary(v) and String.length(v) >= @min_length end)
    |> Enum.uniq_by(fn {_n, v} -> v end)
    |> Enum.sort_by(fn {_n, v} -> -byte_size(v) end)
  end

  @doc "Replace every exact credential value in `term`, recursively."
  @spec mask(term(), pairs()) :: term()
  def mask(term, []), do: term
  def mask(term, pairs), do: do_mask(term, pairs)

  defp do_mask(s, pairs) when is_binary(s) do
    Enum.reduce(pairs, s, fn {name, value}, acc ->
      String.replace(acc, value, "[masked:#{name}]")
    end)
  end

  defp do_mask(%_{} = struct, pairs),
    do: struct |> Map.from_struct() |> do_mask(pairs) |> then(&struct(struct.__struct__, &1))

  defp do_mask(map, pairs) when is_map(map),
    do: Map.new(map, fn {k, v} -> {do_mask(k, pairs), do_mask(v, pairs)} end)

  defp do_mask(list, pairs) when is_list(list), do: Enum.map(list, &do_mask(&1, pairs))

  # Failure reasons and store records are tuples; atoms and numbers pass through unchanged.
  defp do_mask(tuple, pairs) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> Enum.map(&do_mask(&1, pairs)) |> List.to_tuple()

  defp do_mask(other, _pairs), do: other
end
