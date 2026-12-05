defmodule Autonomous.PublishImagesCliTest do
  @moduledoc """
  Runs `scripts/ci/publish-images.sh` against a scripted `docker` (feature 049).
  Registry state is a directory of marker files: `exists-<image>-<tag>` holds the
  revision label of an already published tag; `lookup-error` makes every lookup fail
  with something other than "not found".
  """
  use ExUnit.Case, async: true

  @script Path.expand("../../scripts/ci/publish-images.sh", __DIR__)
  @rev String.duplicate("c", 40)
  @commit "sha-cccccccccccc"

  defp setup_env(existing \\ %{}, opts \\ []) do
    base = Path.join(System.tmp_dir!(), "publish_cli_#{System.unique_integer([:positive])}")
    bin = Path.join(base, "bin")
    state = Path.join(base, "state")
    File.mkdir_p!(bin)
    File.mkdir_p!(state)
    on_exit(fn -> File.rm_rf!(base) end)

    for {{image, tag}, revision} <- existing do
      File.write!(Path.join(state, "exists-#{image}-#{tag}"), revision)
    end

    if opts[:lookup_error], do: File.write!(Path.join(state, "lookup-error"), "")
    if opts[:push_fail], do: File.write!(Path.join(state, "push-fail"), opts[:push_fail])

    log = Path.join(base, "docker.log")

    File.write!(Path.join(bin, "docker"), """
    #!/bin/sh
    echo "$*" >> "#{log}"
    state="#{state}"
    ref_name() { # ghcr.io/org/image:tag -> image-tag
      r="${1##*/}"; echo "${r%%:*}-${r##*:}"
    }
    case "$1 $2" in
      "buildx imagetools")
        ref="$4"
        [ -e "$state/lookup-error" ] && { echo "denied: unauthorized" >&2; exit 1; }
        key="$(ref_name "$ref")"
        if [ ! -e "$state/exists-$key" ]; then echo "ERROR: $ref: not found" >&2; exit 1; fi
        case "$*" in
          *"{{json .Image}}"*)
            # Real buildx prints indented JSON ("key": "value", with a space).
            printf '{\n  "config": {\n    "Labels": {\n      "org.opencontainers.image.revision": "%s"\n    }\n  }\n}\n' "$(cat "$state/exists-$key")" ;;
          *Manifest.Digest*) echo sha256:feedface ;;
        esac
        exit 0 ;;
      "image inspect") echo 104857600; exit 0 ;;
      "tag "*) exit 0 ;;
    esac
    case "$1" in
      tag) exit 0 ;;
      push)
        key="$(ref_name "$2")"
        if [ -e "$state/push-fail" ] && [ "$key" = "$(cat "$state/push-fail")" ]; then
          echo "push failed" >&2; exit 1
        fi
        : > "$state/exists-$key"
        exit 0 ;;
    esac
    exit 0
    """)

    File.chmod!(Path.join(bin, "docker"), 0o755)
    %{base: base, bin: bin, log: log}
  end

  defp run(ctx, args) do
    System.cmd("sh", [@script | args],
      env: [
        {"PATH", ctx.bin <> ":" <> System.get_env("PATH")},
        {"REVISION", @rev},
        {"AUTONOMOUS_REGISTRY", "registry.test/org"},
        {"GITHUB_STEP_SUMMARY", Path.join(ctx.base, "summary.md")}
      ],
      stderr_to_stdout: true
    )
  end

  defp pushes(ctx) do
    if File.exists?(ctx.log) do
      for "push " <> ref <- String.split(File.read!(ctx.log), "\n"), do: ref
    else
      []
    end
  end

  test "edge publishes the commit tag then edge for both images" do
    ctx = setup_env()
    assert {out, 0} = run(ctx, ["edge", @commit])

    assert pushes(ctx) == [
             "registry.test/org/autonomous-release:#{@commit}",
             "registry.test/org/autonomous-engine:#{@commit}",
             "registry.test/org/autonomous-release:edge",
             "registry.test/org/autonomous-engine:edge"
           ]

    assert out =~ "| autonomous-release | edge | published |"

    assert File.read!(Path.join(ctx.base, "summary.md")) =~
             "| autonomous-engine | #{@commit} | published |"

    assert out =~ "100 MiB"
  end

  test "a version release pushes version and commit tags, then latest" do
    ctx = setup_env()
    assert {_, 0} = run(ctx, ["version", @commit, "1.2.3"])

    assert pushes(ctx) == [
             "registry.test/org/autonomous-release:1.2.3",
             "registry.test/org/autonomous-release:#{@commit}",
             "registry.test/org/autonomous-engine:1.2.3",
             "registry.test/org/autonomous-engine:#{@commit}",
             "registry.test/org/autonomous-release:latest",
             "registry.test/org/autonomous-engine:latest"
           ]
  end

  test "an existing version tag is refused and nothing more is pushed" do
    ctx = setup_env(%{{"autonomous-release", "1.2.3"} => @rev})
    assert {out, 1} = run(ctx, ["version", @commit, "1.2.3"])
    assert out =~ "| autonomous-release | 1.2.3 | refused |"
    assert pushes(ctx) == []
  end

  test "an existing commit tag with the same revision is kept; moving tag still moves" do
    ctx =
      setup_env(%{
        {"autonomous-release", @commit} => @rev,
        {"autonomous-engine", @commit} => @rev
      })

    assert {out, 0} = run(ctx, ["edge", @commit])
    assert out =~ "| autonomous-release | #{@commit} | kept |"

    assert pushes(ctx) == [
             "registry.test/org/autonomous-release:edge",
             "registry.test/org/autonomous-engine:edge"
           ]
  end

  test "an existing commit tag with another revision fails and stops" do
    ctx = setup_env(%{{"autonomous-release", @commit} => String.duplicate("d", 40)})
    assert {out, 1} = run(ctx, ["edge", @commit])
    assert out =~ "| autonomous-release | #{@commit} | failed |"
    assert pushes(ctx) == []
  end

  test "a lookup error other than not found fails; absence is never assumed" do
    ctx = setup_env(%{}, lookup_error: true)
    assert {out, 1} = run(ctx, ["edge", @commit])
    assert out =~ "| failed |"
    assert pushes(ctx) == []
  end

  test "a failed wave-1 push skips the moving tag" do
    ctx = setup_env(%{}, push_fail: "autonomous-engine-#{@commit}")
    assert {out, 1} = run(ctx, ["edge", @commit])
    assert out =~ "| autonomous-engine | #{@commit} | failed |"
    refute Enum.any?(pushes(ctx), &String.ends_with?(&1, ":edge"))
  end

  test "bad arguments are a usage error" do
    ctx = setup_env()
    assert {_, 2} = run(ctx, ["nightly", @commit])
    assert {_, 2} = run(ctx, ["version", @commit])
    assert {_, 2} = run(ctx, ["edge"])
  end
end
