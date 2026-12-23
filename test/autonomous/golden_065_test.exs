defmodule Autonomous.Golden065Test do
  @moduledoc """
  Feature 066, FR-012 / T004: bytes recorded at 065 that every later 066 change must keep.
  Run with `UPDATE_GOLDEN=1` only to re-record deliberately (never as part of a 066 change).

  Re-recorded once, deliberately, by feature 071: its `headless_rule` text, retry note, report
  draft block (bugfix phases) and the session budget block that ends every prompt are the
  only differences from the 065 bytes. The clock is pinned (`@now`) so the budget is stable.

  Feature 073 re-recorded `image_tag.txt` alone: generator version 2 changes every image tag.

  Covers every built session request (prompt, model, phase, deadline, env without `PATH` and without the 068 orchestrator-only overlay),
  the raw `priv/prompts/*.md` files, the `run-defaults` JSON and the target image tag.
  """
  use Autonomous.TargetFileCase, async: false

  alias Autonomous.{Attachment, Feature, PhaseRequest}
  alias Autonomous.Issue.Link
  alias Autonomous.TaskPlan.TaskPhase

  @dir Path.expand("../fixtures/golden_065", __DIR__)
  @now ~U[2026-12-19 14:52:30Z]

  @phases [:specify, :clarify, :plan, :tasks, :analyze, :implement, :converge, :describe]

  @run_toml """
  version = 1

  [run]
  plan_stack = ["Python 3"]

  [run.models]
  specify = "opus"
  implement = "sonnet"

  [run.analyze]
  auto_remediation_threshold = "critical"

  [run.limits]
  phase_timeout_min = 30
  """

  defp feature(extra \\ []) do
    struct!(
      Feature,
      [
        id: "012",
        number: 12,
        spec_number: 12,
        slug: "checkout",
        path: "/abs/docs/breakdown/012-checkout.md"
      ] ++ extra
    )
  end

  defp attachment do
    %Attachment{
      original_name: "mockup.png",
      stored_name: "mockup.png",
      type: :png,
      media_type: "image/png",
      size: 1_200_000,
      sha256: "abc"
    }
  end

  defp issue,
    do: %Link{
      number: 42,
      url: "https://github.com/o/r/issues/42",
      title: "t",
      default_branch: "main"
    }

  defp cases do
    plain = feature()
    rich = feature(attachments: [attachment()], issue: issue())
    opts = [cwd: "/wt", container_engine: false, now: @now]
    engine = [cwd: "/wt", container_engine: true, now: @now]

    tp = %TaskPhase{number: 2, title: "Core"}

    phases =
      for phase <- @phases, into: %{} do
        {"build/#{phase}", PhaseRequest.build(plain, phase, opts)}
      end

    rich_phases =
      for phase <- @phases, into: %{} do
        {"build_rich/#{phase}", PhaseRequest.build(rich, phase, opts)}
      end

    Map.merge(phases, rich_phases)
    |> Map.merge(%{
      "build/implement_task_phase" =>
        PhaseRequest.build(plain, :implement, [scope: {:task_phase, tp}] ++ opts),
      "build/implement_sweep" =>
        PhaseRequest.build(
          plain,
          :implement,
          [scope: {:sweep, [%{id: "T001", text: "a"}, %{id: nil, text: "b"}]}] ++ opts
        ),
      "build/implement_whole_list" =>
        PhaseRequest.build(plain, :implement, [scope: :whole_list] ++ opts),
      "build/implement_engine" => PhaseRequest.build(plain, :implement, engine),
      "build/converge_engine" => PhaseRequest.build(plain, :converge, engine),
      "build/resume" =>
        PhaseRequest.build(
          plain,
          :plan,
          [resume_prompt: "fix it", background_retry: ["sleep 1"]] ++ opts
        ),
      "remediation" =>
        PhaseRequest.build_remediation(plain, "sonnet",
          cwd: "/wt",
          prompt: "do the thing",
          now: @now
        ),
      "remediation_rich" =>
        PhaseRequest.build_remediation(rich, "opus",
          cwd: "/wt",
          prompt: "do the thing",
          now: @now
        ),
      "init/1" => PhaseRequest.build_init(cwd: "/wt/init", now: @now),
      "init/2" =>
        PhaseRequest.build_init(
          cwd: "/wt/init",
          now: @now,
          attempt: 2,
          fork: "abc123",
          feedback: "check 2 failed\n```\nx\n```"
        )
    })
    |> Map.new(fn {name, req} ->
      {name,
       %{
         "prompt" => req.prompt,
         "model" => req.model,
         "phase" => Atom.to_string(req.phase),
         "deadline_ms" => req.deadline_ms,
         "env" =>
           req.env
           |> Map.delete("PATH")
           # 068 overlay entries (host-dependent `RELEASE_*` names); guarded by session_env_isolation_test.
           |> Map.reject(fn {name, _} -> Autonomous.SessionEnv.orchestrator_only?(name) end)
       }}
    end)
  end

  defp check(path, actual) do
    if System.get_env("UPDATE_GOLDEN") == "1" do
      File.write!(path, actual)
    else
      assert File.read!(path) == actual, "golden drift: #{Path.relative_to_cwd(path)}"
    end
  end

  test "every built session request equals the 065 bytes" do
    actual = cases() |> Enum.sort() |> Map.new() |> sorted_json()
    check(Path.join(@dir, "requests.json"), actual)
  end

  test "every prompt file is rendered for the default harness exactly as at 065" do
    names = Path.wildcard(Path.join(@dir, "prompts/*.md")) |> Enum.map(&Path.basename(&1, ".md"))
    assert names != []

    for name <- names do
      expected = File.read!(Path.join([@dir, "prompts", name <> ".md"]))
      assert rendered(name) == expected, "prompt drift: #{name}"
    end
  end

  test "run-defaults JSON for a full [run] table equals the 065 bytes", %{repo: repo} do
    write_target_file(repo, @run_toml, commit: true)
    {0, out} = run_defaults(repo)
    check(Path.join(@dir, "run_defaults.json"), out)
  end

  test "the target image tag for a minimal target file equals the 065 value", %{repo: repo} do
    seed!(repo)
    script = Path.expand("../../scripts/target_image.py", __DIR__)

    code = """
    import importlib.util, sys
    spec = importlib.util.spec_from_file_location("ti", sys.argv[1])
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    print(m.Plan(sys.argv[2], "seg", "sha256:basebase", m.load_target_file(sys.argv[2])).tag)
    """

    {out, 0} =
      System.cmd("python3", ["-I", "-c", code, script, repo],
        env: [{"PYTHONDONTWRITEBYTECODE", "1"}]
      )

    check(Path.join(@dir, "image_tag.txt"), out)
  end

  # A prompt pack rendered for the default harness is its 065 bytes (T014: placeholders for
  # tool words and invocations render today's text).
  defp rendered(name), do: Autonomous.Prompts.render(name)

  defp sorted_json(map) do
    inner =
      map
      |> Enum.sort()
      |> Enum.map_join(",\n", fn {k, v} ->
        "  " <> Jason.encode!(k) <> ": " <> Jason.encode!(v)
      end)

    "{\n" <> inner <> "\n}\n"
  end
end
