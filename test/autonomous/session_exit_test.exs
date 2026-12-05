defmodule Autonomous.SessionExitTest do
  use ExUnit.Case, async: true

  alias Autonomous.SessionExit

  defmodule FakeExit do
    defstruct [:status, :stderr]
  end

  test "extracts stderr from a ProcessExit-shaped term three tuples deep" do
    reason =
      {:initialize_failed, {:channel_exit, {:process_exit, %{status: 1, stderr: "bad json\n"}}}}

    assert %{kind: :start_failed, excerpt: "bad json"} = SessionExit.classify(reason, false)
  end

  test "walks structs" do
    reason = {:shutdown, {:x, %FakeExit{status: 1, stderr: "boom"}}}
    assert %{excerpt: "boom"} = SessionExit.classify(reason, false)
  end

  test "finds stderr in keyword lists" do
    assert %{excerpt: "kw"} = SessionExit.classify([a: 1, stderr: "kw"], false)
  end

  test "falls back to inspect when no stderr" do
    assert %{excerpt: excerpt} = SessionExit.classify({:oops, :nope}, false)
    assert excerpt == "{:oops, :nope}"
  end

  test "bounds excerpt to 2,000 graphemes" do
    big = String.duplicate("é", 5_000)
    assert %{excerpt: e} = SessionExit.classify(%{stderr: big}, false)
    assert String.length(e) == 2_000
  end

  test "collapses whitespace runs and trims" do
    assert %{excerpt: "a b c"} = SessionExit.classify(%{stderr: "  a\n\n b\t c \n"}, true)
  end

  test "empty stderr becomes 'no output captured'" do
    assert %{excerpt: "no output captured"} = SessionExit.classify(%{stderr: " \n "}, false)
    assert %{excerpt: "no output captured"} = SessionExit.classify(%{stderr: ""}, false)
  end

  test "kind follows started?" do
    assert %{kind: :start_failed} = SessionExit.classify(:x, false)
    assert %{kind: :ended_early} = SessionExit.classify(:x, true)
  end

  test "never raises on odd terms" do
    improper = [1 | :tail]
    terms = [improper, self(), fn -> :ok end, make_ref(), {:a, improper}, %{stderr: 5}, nil]

    for t <- terms, started <- [true, false] do
      assert %{excerpt: e} = SessionExit.classify(t, started)
      assert e != ""
    end
  end

  # ---- event-based classification (feature 065) ----------------------------

  describe "classify_failure/2" do
    test "ready: false is :start_failed, ready: true is :ended_early" do
      assert %{kind: :start_failed} = SessionExit.classify_failure(%{"ready" => false}, [])
      assert %{kind: :start_failed} = SessionExit.classify_failure(%{}, [])
      assert %{kind: :ended_early} = SessionExit.classify_failure(%{"ready" => true}, [])
    end

    test "excerpt prefers the process's own stderr" do
      failure = %{
        "ready" => true,
        "process" => %{"stderr" => "from process"},
        "error" => "ACP process failed"
      }

      assert %{excerpt: "from process"} = SessionExit.classify_failure(failure, ["collected"])
    end

    test "then the collected stderr lines, then the error text" do
      failure = %{"ready" => true, "process" => %{"stderr" => " \n"}, "error" => "the error"}

      assert %{excerpt: "line one line two"} =
               SessionExit.classify_failure(failure, ["line one", "line two"])

      assert %{excerpt: "the error"} = SessionExit.classify_failure(failure, [])
      assert %{excerpt: "the error"} = SessionExit.classify_failure(failure, nil)
    end

    test "process diagnostics with atom keys are read too" do
      failure = %{"ready" => false, "process" => %{stderr: "atom keyed"}}
      assert %{excerpt: "atom keyed"} = SessionExit.classify_failure(failure, [])
    end

    test "excerpt is whitespace-collapsed and capped at 2,000 characters" do
      big = String.duplicate("é ", 3_000)
      assert %{excerpt: e} = SessionExit.classify_failure(%{"process" => %{"stderr" => big}}, [])
      assert String.length(e) == 2_000
      refute e =~ "  "
    end

    test "nothing to say becomes 'no output captured'" do
      assert %{excerpt: "no output captured"} = SessionExit.classify_failure(%{}, [])
    end
  end
end
