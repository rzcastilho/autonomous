defmodule Autonomous.Store.LossMonitor do
  @moduledoc """
  Reports committed writes that never reached disk.

  When `:mnesia` cannot read back its own transaction log it deletes the log,
  prints one "Data may be missing" line and carries on: memory still holds the
  rows, disk does not, and no `Store.Writer` call fails. The loss only shows
  after a restart — a lost run-sequence bump once made two waves share a run
  id. This process subscribes to `:mnesia` system events and turns that line
  into `[:speckit, :store, :writes_dropped]`, which is logged as an error and
  shown in the console feed.

  It only reports. It never changes `Store.Health`, so a run keeps going, and
  it cannot see a loss that happens while the store boots, before it starts.
  """

  use GenServer

  alias Autonomous.Store.Mnesia

  @retry_ms 1_000

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc "The rendered message when a `:mnesia` system event reports lost data, else `nil`."
  @spec loss(term()) :: String.t() | nil
  def loss({kind, format, args})
      when kind in [:mnesia_info, :mnesia_warning, :mnesia_error] and is_list(args) do
    text = format |> :io_lib.format(args) |> IO.chardata_to_string()

    if text =~ "Data may be missing",
      do: text |> String.split() |> Enum.join(" "),
      else: nil
  rescue
    # An event we cannot render is not one we can classify.
    _ -> nil
  end

  def loss(_event), do: nil

  @impl true
  def init(_opts) do
    # `:mnesia` links its subscribers, so stopping it would take this process down.
    Process.flag(:trap_exit, true)
    {:ok, subscribe(%{})}
  end

  @impl true
  def handle_info({:mnesia_system_event, event}, state) do
    if detail = loss(event) do
      :telemetry.execute([:speckit, :store, :writes_dropped], %{}, %{detail: detail})
    end

    {:noreply, state}
  end

  def handle_info({:EXIT, _pid, _reason}, state) do
    Process.send_after(self(), :subscribe, @retry_ms)
    {:noreply, state}
  end

  def handle_info(:subscribe, state), do: {:noreply, subscribe(state)}
  def handle_info(_other, state), do: {:noreply, state}

  defp subscribe(state) do
    with {:error, _reason} <- Mnesia.subscribe_system() do
      Process.send_after(self(), :subscribe, @retry_ms)
    end

    state
  end
end
