defmodule Autonomous.SettingSourceTest do
  use ExUnit.Case, async: true

  alias Autonomous.{RunDefaults, SettingSource}

  defp snapshot(run) do
    {:ok, t} = RunDefaults.decode(Jason.encode!(%{"version" => 1, "run" => run}))
    t
  end

  describe "capture_sources/3" do
    test "covers exactly the nine recorded keys, never pr_base/pr_remote" do
      sources = SettingSource.capture_sources([], nil, [])
      assert map_size(sources) == 9
      refute Map.has_key?(sources, "pr_base")
      refute Map.has_key?(sources, "pr_remote")
      assert Enum.all?(Map.values(sources), &(&1 == "default"))
    end

    test "each source wins in order: recorded, run option, file, default" do
      snap = snapshot(%{"plan_stack" => ["a"], "clarify" => %{"max_rounds" => 2}})

      sources =
        SettingSource.capture_sources(
          [clarify_max_rounds: 3, auto_remediation: false],
          snap,
          [:plan_stack, :clarify_max_rounds]
        )

      # recorded beats option and file
      assert sources["plan_stack"] == "recorded"
      assert sources["clarify_max_rounds"] == "recorded"
      # option beats file/default
      assert sources["auto_remediation"] == "run_option"
      assert sources["interactive_clarify"] == "default"
    end

    test "a file-declared key not given as an option is file, even when equal to the default" do
      snap = snapshot(%{"analyze" => %{"auto_remediation_attempt_limit" => 2}})
      sources = SettingSource.capture_sources([], snap, [])
      assert sources["auto_remediation_attempt_limit"] == "file"
    end

    test "an option beats the file" do
      snap = snapshot(%{"analyze" => %{"auto_remediation_model" => "opus"}})

      assert SettingSource.capture_sources([auto_remediation_model: "sonnet"], snap, [])[
               "auto_remediation_model"
             ] == "run_option"
    end
  end

  describe "config_source/2" do
    test "models: live edit beats file beats default, per phase" do
      snap = snapshot(%{"models" => %{"implement" => "opus", "plan" => "opus"}})
      ctx = %{snapshot: snap, live_edited: MapSet.new([:implement])}

      assert SettingSource.config_source("run.models.implement", ctx) == :live_edit
      assert SettingSource.config_source("run.models.plan", ctx) == :file
      assert SettingSource.config_source("run.models.tasks", ctx) == :default
    end

    test "other keys are file or default" do
      snap = snapshot(%{"limits" => %{"implement_chunk_timeout_per_task_min" => 9}})
      ctx = %{snapshot: snap, live_edited: MapSet.new()}

      assert SettingSource.config_source("run.limits.implement_chunk_timeout_per_task_min", ctx) ==
               :file

      assert SettingSource.config_source("run.limits.phase_timeout_min", ctx) == :default
      assert SettingSource.config_source("run.plan_stack", %{ctx | snapshot: nil}) == :default
    end
  end

  describe "bugfix attempt limit (070)" do
    test "carries a source only when an option, the record or the file set it" do
      key = "bugfix_max_attempts"
      filed = snapshot(%{"bugfix" => %{"max_attempts" => 3}})

      refute Map.has_key?(SettingSource.capture_sources([], nil, []), key)
      assert SettingSource.capture_sources([], filed, [])[key] == "file"

      opts = [bugfix_max_attempts: 4]
      assert SettingSource.capture_sources(opts, filed, [])[key] == "run_option"

      assert SettingSource.capture_sources(opts, filed, [:bugfix_max_attempts])[key] ==
               "recorded"

      assert :bugfix_max_attempts in SettingSource.recorded_keys()
    end

    test "a resume that fell through writes a source only when the file declares it" do
      filed = snapshot(%{"bugfix" => %{"max_attempts" => 3}})
      fell = [:bugfix_max_attempts]

      assert SettingSource.resume_updates([], fell, nil) == %{}
      assert SettingSource.resume_updates([], fell, filed) == %{"bugfix_max_attempts" => "file"}

      assert SettingSource.resume_updates(fell, [], nil) ==
               %{"bugfix_max_attempts" => "recorded"}
    end
  end

  describe "label/1 and normalize/1" do
    test "labels render with spaces, nil reads as recorded" do
      assert SettingSource.label("run_option") == "run option"
      assert SettingSource.label(:live_edit) == "live edit"
      assert SettingSource.label(nil) == "recorded"
    end

    test "normalize maps unknown and nil to :recorded" do
      assert SettingSource.normalize("file") == :file
      assert SettingSource.normalize(nil) == :recorded
      assert SettingSource.normalize("weird") == :recorded
    end
  end
end
