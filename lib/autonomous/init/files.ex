defmodule Autonomous.Init.Files do
  @moduledoc """
  Atomic owner-only JSON files in an init state directory (feature 061).

  Every `Init.*` read or write of a state file goes through here (the
  `init_no_inference_guard_test` rule: the init path touches only the state
  directory it was given, never a file of the target).
  """

  @doc "Write `map` as JSON to `path` atomically (temp file + rename), mode `0600`."
  @spec write_json(Path.t(), map()) :: :ok | {:error, {Path.t(), atom()}}
  def write_json(path, %{} = map) do
    tmp = path <> ".tmp"

    with :ok <- File.write(tmp, Jason.encode!(map)),
         :ok <- File.chmod(tmp, 0o600),
         :ok <- File.rename(tmp, path) do
      :ok
    else
      {:error, posix} ->
        _ = File.rm(tmp)
        {:error, {path, posix}}
    end
  end

  @doc "Read a JSON object from `path`."
  @spec read_json(Path.t()) :: {:ok, map()} | {:error, {Path.t(), term()}}
  def read_json(path) do
    with {:ok, body} <- File.read(path),
         {:ok, %{} = map} <- Jason.decode(body) do
      {:ok, map}
    else
      {:error, reason} -> {:error, {path, reason}}
      _ -> {:error, {path, :not_an_object}}
    end
  end
end
