defmodule Autonomous.Web.RunSettingsView do
  @moduledoc """
  Pure projection of a run's recorded settings (`RunContext.to_map/1`) into
  ordered `{key, value}` rows for a record block (033, data-model §1).

  Only keys in `RunContext.keys/0` are emitted, so a bookkeeping key
  (`__given__`, anything `__`-prefixed) can never reach the page.
  039: the retired `budget_usd`/`containment_profile` keys a pre-039 record
  may still carry are dropped, never shown. Never calls `inspect/1`
  (research R3).
  """

  alias Autonomous.{RunContext, SettingSource}

  @dropped ~w(budget_usd containment_profile)

  @allowed (for key <- RunContext.keys(), Atom.to_string(key) not in @dropped do
              Atom.to_string(key)
            end)

  @doc "One row per recorded setting, in `RunContext` key order; string key wins over atom key."
  @spec rows(map() | nil) :: [{String.t(), String.t()}]
  def rows(settings) when is_map(settings) do
    for key <- @allowed, {:ok, value} <- [fetch(settings, key)], shown?(key, value) do
      {key, format_value(value)}
    end
  end

  def rows(_other), do: []

  # 066: a run that routes nothing records no harness, and a Claude-only run's page is
  # unchanged — the harness rows appear only once a route exists. 070: the bugfix attempt
  # limit likewise appears only on a record that holds it.
  defp shown?(key, nil)
       when key in ~w(harness_default harness_routes bugfix_max_attempts bugfix_max_refixes
                      bugfix_accept_deferred),
       do: false

  defp shown?(_key, _value), do: true

  @doc """
  `rows/1` plus the source of each value (feature 059): `{key, value, source}` with `source`
  one of `:run_option | :recorded | :file | :default`. `sources` is the run record's
  `sources` map; `nil` (a pre-v11 record) or a missing key reads as `:recorded`.
  `pr_base`/`pr_remote` are not file-declarable and carry no source (`nil`).
  """
  @spec rows(map() | nil, map() | nil) :: [{String.t(), String.t(), atom() | nil}]
  def rows(settings, sources) do
    with_source = MapSet.new(SettingSource.recorded_keys(), &Atom.to_string/1)

    for {key, value} <- rows(settings) do
      source =
        if MapSet.member?(with_source, key),
          do: SettingSource.normalize((sources || %{})[key]),
          else: nil

      {key, value, source}
    end
  end

  defp fetch(settings, key) do
    case Map.fetch(settings, key) do
      {:ok, _} = found -> found
      :error -> fetch_atom(settings, key)
    end
  end

  defp fetch_atom(settings, key) do
    Enum.find_value(settings, :error, fn
      {k, v} when is_atom(k) -> if Atom.to_string(k) == key, do: {:ok, v}
      _ -> nil
    end)
  end

  @doc "Render a setting or amendment value as plain text — no quoting artefacts, no `inspect/1`."
  @spec format_value(term()) :: String.t()
  def format_value(nil), do: "—"
  def format_value(true), do: "true"
  def format_value(false), do: "false"
  def format_value(value) when is_atom(value), do: ":" <> Atom.to_string(value)
  def format_value(value) when is_integer(value), do: Integer.to_string(value)
  def format_value(value) when is_float(value), do: Float.to_string(value)
  def format_value([]), do: "—"
  def format_value(""), do: "—"
  def format_value(value) when is_binary(value), do: value
  def format_value(value) when is_list(value), do: Enum.map_join(value, ", ", &format_value/1)

  def format_value(%{} = value) do
    value
    |> Map.drop([:__struct__])
    |> Enum.reject(fn {k, _} -> hidden_key?(k) end)
    |> Enum.sort_by(fn {k, _} -> to_string(k) end)
    |> Enum.map_join(" ", fn {k, v} -> "#{k}=#{format_value(v)}" end)
  end

  def format_value(value) when is_tuple(value),
    do: "{" <> (value |> Tuple.to_list() |> Enum.map_join(", ", &format_value/1)) <> "}"

  def format_value(_other), do: "—"

  defp hidden_key?(k) when is_atom(k) or is_binary(k), do: String.starts_with?(to_string(k), "__")
  defp hidden_key?(_k), do: false
end
