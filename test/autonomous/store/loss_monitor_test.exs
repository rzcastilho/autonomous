defmodule Autonomous.Store.LossMonitorTest do
  use ExUnit.Case, async: false

  alias Autonomous.{ConsoleReadModel, Telemetry}
  alias Autonomous.Store.LossMonitor

  # Verbatim from `mnesia_log:open_log/6`, as seen on 2026-12-30.
  @lost {:mnesia_info, ~c"Data may be missing, Corrupt logfile deleted: ~tp, ~tp ~n",
         [~c"/store/PREVIOUS.LOG", {:file_error, ~c"/store/PREVIOUS.LOG", :enoent}]}

  defp attach do
    test_pid = self()
    id = {__MODULE__, make_ref()}

    :telemetry.attach(
      id,
      [:speckit, :store, :writes_dropped],
      fn _event, _measurements, meta, _config -> send(test_pid, {:dropped, meta}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
  end

  test "loss/1 recognizes both `:mnesia` data-loss messages" do
    assert LossMonitor.loss(@lost) =~ "Corrupt logfile deleted"

    assert LossMonitor.loss(
             {:mnesia_info, ~c"Data may be missing, log ~tp repaired: Lost ~p bytes~n",
              [~c"/store/LATEST.LOG", 12]}
           ) =~ "Lost 12 bytes"
  end

  test "loss/1 ignores other events and ones it cannot render" do
    assert LossMonitor.loss({:mnesia_up, node()}) == nil
    assert LossMonitor.loss({:mnesia_info, ~c"Transaction log dumped~n", []}) == nil
    assert LossMonitor.loss({:mnesia_info, ~c"Data may be missing ~p", []}) == nil
  end

  test "the running monitor is subscribed to `:mnesia` and emits the event" do
    attach()
    :mnesia_lib.report_system_event(@lost)
    assert_receive {:dropped, %{detail: detail}}, 1_000
    assert detail =~ "PREVIOUS.LOG"
  end

  test "the monitor subscribes again after losing its subscription" do
    attach()
    pid = Process.whereis(LossMonitor)
    {:ok, _node} = unsubscribe(pid)
    send(pid, {:EXIT, self(), :shutdown})
    Process.sleep(1_200)

    :mnesia_lib.report_system_event(@lost)
    assert_receive {:dropped, _meta}, 1_000
    assert Process.whereis(LossMonitor) == pid
  end

  # `:mnesia.unsubscribe/1` acts on the caller, so run it inside the monitor.
  defp unsubscribe(pid) do
    test_pid = self()

    :sys.replace_state(pid, fn state ->
      send(test_pid, {:unsubscribed, :mnesia.unsubscribe(:system)})
      state
    end)

    assert_receive {:unsubscribed, result}
    result
  end

  test "the event is handled by the logger and shown in the console feed" do
    assert [:speckit, :store, :writes_dropped] in Telemetry.events()

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        Telemetry.handle_event([:speckit, :store, :writes_dropped], %{}, %{detail: "x"}, nil)
      end)

    assert log =~ "a restart will lose them"

    model =
      ConsoleReadModel.apply_event(
        ConsoleReadModel.new(),
        [:speckit, :store, :writes_dropped],
        %{},
        %{detail: "x"}
      )

    assert [%{text: "store dropped recent writes" <> _}] = model.feed
  end
end
