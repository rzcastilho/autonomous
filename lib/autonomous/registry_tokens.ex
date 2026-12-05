defmodule Autonomous.RegistryTokens do
  @moduledoc """
  Private package-registry tokens (feature 060), pure.

  A `[[registry]]` entry never carries a credential: its token lives in the host
  variable `AUTONOMOUS_REGISTRY_TOKEN_<NAME>` (name upper-cased, `-` -> `_`).
  `scripts/target_file.py` `registry_variable/1` derives the same name; the two are
  held equal by `registry_tokens_test`. Nothing here reads the OS environment.
  """

  @prefix "AUTONOMOUS_REGISTRY_TOKEN_"
  @min_length 8

  @doc "Prefix of every registry token variable."
  @spec prefix() :: String.t()
  def prefix, do: @prefix

  @doc "Host variable holding the token of the registry named `name`."
  @spec variable(String.t()) :: String.t()
  def variable(name) when is_binary(name),
    do: @prefix <> (name |> String.upcase() |> String.replace("-", "_"))

  @doc """
  `{variable, value}` pairs for the prefixed variables of `env` (a map) whose value
  is at least #{@min_length} characters. Order follows the variable name.
  """
  @spec pairs(%{optional(String.t()) => String.t() | nil}) :: [{String.t(), String.t()}]
  def pairs(env) when is_map(env) do
    env
    |> Enum.filter(fn {name, value} ->
      is_binary(name) and String.starts_with?(name, @prefix) and is_binary(value) and
        String.length(value) >= @min_length
    end)
    |> Enum.sort()
  end
end
