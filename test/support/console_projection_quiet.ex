defmodule Autonomous.ConsoleProjectionQuiet do
  @moduledoc """
  Silences the app's node-global `ConsoleProjection` reconcile ticks for one test.

  Every 2 s the projection probes the Coordinator and broadcasts
  `{:console, :reconciled, …}`, and every open console LiveView rebuilds its view
  from the projection on that message. A test that feeds a view by hand
  (`send(view.pid, {:console, :feature_updated | :feed, …})`) or broadcasts its
  own `delayed?: true` loses that state whenever a tick lands mid-test — the
  flaky failures this module exists to remove.

  `handle_info(:reconcile, state)` is a no-op while a probe is in flight, so a
  placeholder probe ref stops the ticks; `read/1` and telemetry folding keep
  working. The ref is cleared when the test exits. A real probe already in
  flight replies with its own ref and falls through to the stale-message clause.
  """

  alias Autonomous.ConsoleProjection

  @spec quiet_reconcile() :: :ok
  def quiet_reconcile do
    case Process.whereis(ConsoleProjection) do
      nil ->
        :ok

      pid ->
        :sys.replace_state(pid, &%{&1 | probe: make_ref()})

        ExUnit.Callbacks.on_exit(fn ->
          if Process.alive?(pid), do: :sys.replace_state(pid, &%{&1 | probe: nil})
        end)

        :ok
    end
  end
end
