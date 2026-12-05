defmodule Autonomous.Ledger do
  @moduledoc """
  Cost accumulator as a `GenServer` (039: informational only).

  Holds one quantity, `committed` — the spend every phase attempt records via
  `record/3` (actual cost when the session reports one, the per-phase
  estimate otherwise; `Cost.for_phase/2`). It feeds the run report's `spend`,
  the console topbar and `close_run(spend_usd: …)`. Nothing reads it to
  decide anything: there is no budget, no reservation and no breaker — runs
  never stop, drain or refuse because of spend.
  """

  use GenServer

  # ---- Client API ---------------------------------------------------------

  @doc """
  Start the ledger. Options:

  * `:name` — process name (defaults to `#{inspect(__MODULE__)}`).
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Record spend. `ref` is ignored (kept for the actions' existing call shape —
  they always pass `nil`). Returns the new committed total.
  """
  @spec record(GenServer.server(), term(), number()) :: number()
  def record(server \\ __MODULE__, _ref, amount) when is_number(amount) and amount >= 0 do
    GenServer.call(server, {:record, amount, :actual})
  end

  @doc """
  Record spend and how it was known (`:actual | :tokens | :estimate`, `Cost`, 065), so the
  report can say how much of the total is not a reported figure. Returns the new total.
  """
  @spec record(GenServer.server(), term(), number(), Autonomous.Cost.kind()) :: number()
  def record(server, _ref, amount, kind)
      when is_number(amount) and amount >= 0 and kind in [:actual, :tokens, :estimate] do
    GenServer.call(server, {:record, amount, kind})
  end

  @doc """
  Spend recorded by this process, split by kind: `%{actual:, tokens:, estimate:}`. A figure
  restored on resume (`restore/2`) has no kind; `restore_shares/2` seeds the shares from the
  run's cost entries, so after a resume the shares can still sum to less than `spent/1` when an
  entry is missing.
  """
  @spec shares(GenServer.server()) :: %{Autonomous.Cost.kind() => number()}
  def shares(server \\ __MODULE__), do: GenServer.call(server, :shares)

  @doc "Committed spend so far."
  @spec spent(GenServer.server()) :: number()
  def spent(server \\ __MODULE__), do: GenServer.call(server, :spent)

  @doc """
  Restore committed spend from a recorded figure on resume (FR-012).
  Sets `committed = max(committed, recorded)` — idempotent and monotonic
  (never lowers an already-higher live value). See
  `specs/009-crash-recovery/contracts/ledger-restore.md`.
  """
  @spec restore(GenServer.server(), number()) :: number()
  def restore(server \\ __MODULE__, recorded) when is_number(recorded) and recorded >= 0 do
    GenServer.call(server, {:restore, recorded})
  end

  @doc """
  Restore the per-kind shares from the run's recorded cost entries on resume (`restore/2` has
  only the total). Each share is `max(live, recorded)`, like `restore/2`; an entry whose kind
  is unknown to `Cost` counts as `:actual` (pre-065 records).
  """
  @spec restore_shares(GenServer.server(), %{atom() => number()}) :: :ok
  def restore_shares(server \\ __MODULE__, recorded) when is_map(recorded),
    do: GenServer.call(server, {:restore_shares, recorded})

  @doc "Snapshot: `%{committed: number}`."
  @spec snapshot(GenServer.server()) :: %{committed: number()}
  def snapshot(server \\ __MODULE__), do: GenServer.call(server, :snapshot)

  # ---- Server -------------------------------------------------------------

  @impl true
  def init(_opts), do: {:ok, %{committed: 0, shares: %{actual: 0, tokens: 0, estimate: 0}}}

  @impl true
  def handle_call({:restore, recorded}, _from, state) do
    committed = max(state.committed, recorded)
    {:reply, committed, %{state | committed: committed}}
  end

  def handle_call({:record, amount, kind}, _from, state) do
    committed = state.committed + amount
    shares = Map.update!(state.shares, kind, &(&1 + amount))
    {:reply, committed, %{state | committed: committed, shares: shares}}
  end

  def handle_call(:shares, _from, state), do: {:reply, state.shares, state}

  def handle_call({:restore_shares, recorded}, _from, state) do
    shares =
      Map.new(state.shares, fn {kind, live} -> {kind, max(live, Map.get(recorded, kind, 0))} end)

    {:reply, :ok, %{state | shares: shares}}
  end

  def handle_call(:spent, _from, state), do: {:reply, state.committed, state}

  def handle_call(:snapshot, _from, state), do: {:reply, %{committed: state.committed}, state}
end
