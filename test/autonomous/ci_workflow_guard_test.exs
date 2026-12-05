defmodule Autonomous.CiWorkflowGuardTest do
  @moduledoc """
  Text guards over `.github/workflows/*.yml` and `.github/actions/**/action.yml`
  (feature 049). Hermetic: reads files only; no network, no Docker.
  """
  use ExUnit.Case, async: true

  @ci ".github/workflows/ci.yml"
  @mix_setup ".github/actions/mix-setup/action.yml"
  @retention ".github/workflows/retention.yml"

  defp workflow_files do
    Path.wildcard(".github/workflows/*.yml") ++ Path.wildcard(".github/actions/**/action.yml")
  end

  defp read!(path), do: File.read!(path)

  defp all_text, do: Enum.map(workflow_files(), &{&1, read!(&1)})

  # The body of one top-level job in a workflow file (2-space indented key).
  defp job_body(text, job) do
    case Regex.run(~r/^  #{job}:\s*\n((?:(?:    .*)?\n)*)/m, text) do
      [_, body] -> body
      nil -> nil
    end
  end

  describe "workflow inventory" do
    test "ci.yml and the mix-setup action exist" do
      assert File.regular?(@ci), "#{@ci} is missing"
      assert File.regular?(@mix_setup), "#{@mix_setup} is missing"
    end
  end

  describe "forbidden constructs in every workflow and action" do
    test "no pull_request_target" do
      for {path, text} <- all_text() do
        refute text =~ "pull_request_target", "#{path} uses pull_request_target"
      end
    end

    test "no opt-in suites, model credentials or tokens" do
      forbidden = [
        "--include",
        "integration",
        "census",
        "ANTHROPIC_",
        "CLAUDE_CODE_OAUTH_TOKEN",
        "GH_TOKEN"
      ]

      for {path, text} <- all_text(), word <- forbidden do
        refute text =~ word, "#{path} mentions #{word}"
      end
    end

    test "no Elixir or OTP version literal" do
      for {path, text} <- all_text() do
        refute text =~ "elixir-version", "#{path} pins elixir-version"
        refute text =~ "otp-version", "#{path} pins otp-version"
      end
    end

    test "no continue-on-error" do
      for {path, text} <- all_text() do
        refute text =~ "continue-on-error", "#{path} uses continue-on-error"
      end
    end

    test "no retry wrapper around mix test" do
      for {path, text} <- all_text() do
        refute text =~ ~r/nick-fields|retry-action|\bretry\b.*mix test|until .*mix test/i,
               "#{path} wraps mix test in a retry"
      end
    end
  end

  describe "action references" do
    test "every uses: is a local action or pinned to a 40-hex commit" do
      for {path, text} <- all_text(),
          [_, ref] <- Regex.scan(~r/^\s*-?\s*uses:\s*(\S+)/m, text) do
        ok? =
          String.starts_with?(ref, "./.github/actions/") or
            Regex.match?(~r/^[\w.-]+\/[\w.\/-]+@[0-9a-f]{40}$/, ref)

        assert ok?, "#{path}: `uses: #{ref}` is neither local nor pinned by commit SHA"
      end
    end
  end

  describe "ci.yml" do
    setup do
      {:ok, text: read!(@ci)}
    end

    test "top-level permissions are exactly contents: read", %{text: text} do
      assert text =~ ~r/^permissions:\n  contents: read\n(?=\n|\S|\z)/m
    end

    test "triggers are pull_request and push only", %{text: text} do
      assert text =~ ~r/^on:\n  pull_request:/m
      assert text =~ ~r/^  push:/m
      refute text =~ "workflow_dispatch"
      refute text =~ ~r/^  schedule:/m
    end

    test "cancel-in-progress is limited to pull requests", %{text: text} do
      assert [_, expr] = Regex.run(~r/cancel-in-progress:\s*(.+)/, text)
      assert expr =~ "pull_request"
    end

    test "defines the compile, format and test jobs", %{text: text} do
      for job <- ~w(compile format test) do
        assert job_body(text, job), "ci.yml has no job `#{job}`"
      end
    end

    test "compile, format and test run the expected commands", %{text: text} do
      assert job_body(text, "compile") =~ "mise exec -- mix compile --warnings-as-errors"
      assert job_body(text, "format") =~ "mise exec -- mix format --check-formatted"
      test_body = job_body(text, "test")
      assert test_body =~ ~r/^\s+run: mise exec -- mix test\s*$/m
      assert test_body =~ "mix-env: test"
    end

    test "every gate job checks out then uses mix-setup", %{text: text} do
      for job <- ~w(compile format test) do
        body = job_body(text, job)
        assert body =~ "actions/checkout@"
        assert body =~ "uses: ./.github/actions/mix-setup"
      end
    end
  end

  describe "approved runners" do
    test "every job runs on an approved runner" do
      for {path, text} <- all_text(),
          [_, label] <- Regex.scan(~r/^\s*runs-on:\s*(\S+)/m, text) do
        assert label in ~w(ubuntu-latest),
               "#{path}: runs-on: #{label} is not an approved runner"
      end
    end
  end

  describe "action allowlist" do
    test "only GitHub-owned (actions/*) or local actions are used" do
      for {path, text} <- all_text(),
          [_, ref] <- Regex.scan(~r/^\s*-?\s*uses:\s*(\S+)/m, text) do
        assert String.starts_with?(ref, ["./.github/actions/", "actions/"]),
               "#{path}: `uses: #{ref}` is third-party; the action allowlist rejects it"
      end
    end
  end

  describe "images job" do
    setup do
      text = read!(@ci)
      {:ok, text: text, body: job_body(text, "images")}
    end

    test "ci.yml defines the images job", %{body: body} do
      assert body, "ci.yml has no job `images`"
    end

    test "images never logs in, pushes or gets package write access", %{body: body} do
      refute body =~ "docker login"
      refute body =~ "--push"
      refute body =~ "push: true"
      refute body =~ "packages: write"
    end

    test "the only if: always() steps in images are stop steps", %{body: body} do
      steps = String.split(body, ~r/^      - /m, trim: true)

      for step <- steps, step =~ "if: always()" do
        assert step =~ ~r/name: .*stop/i, "non-stop step uses if: always():\n#{step}"
        assert step =~ "image-runtime-check.sh stop"
      end

      assert body =~ "if: always()"
    end

    test "builds through the bake file and runs the runtime check on dev and release", %{
      body: body
    } do
      assert body =~ "docker buildx bake -f docker-bake.hcl ci --load"
      assert body =~ "type=local"

      for step <- ~w(prepare start entrypoint) do
        assert body =~ "image-runtime-check.sh #{step} dev"
      end

      for step <- ~w(start entrypoint) do
        assert body =~ "image-runtime-check.sh #{step} release"
      end
    end

    test "runs every release step for release and release-any, then stops both always (feature 050)",
         %{body: body} do
      assert body =~ "image-runtime-check.sh start release autonomous-release:ci"
      assert body =~ "image-runtime-check.sh start release-any autonomous-release:ci"

      # both containers are booted back to back, before any step runs
      assert :binary.match(body, "start release-any") != :nomatch
      {a, _} = :binary.match(body, "start release autonomous")
      {b, _} = :binary.match(body, "start release-any")
      {c, _} = :binary.match(body, "entrypoint release\n")
      assert a < b and b < c

      for kind <- ~w(release release-any),
          step <- ~w(entrypoint identity worktree) do
        assert body =~ "name: Runtime check #{kind} - #{step}\n"
        assert body =~ ~r/image-runtime-check\.sh #{step} #{kind}$/m
      end

      for step <- ~w(identity worktree) do
        assert body =~ "name: Runtime check dev - #{step}\n"
        assert body =~ ~r/image-runtime-check\.sh #{step} dev$/m
      end

      for kind <- ~w(release release-any) do
        assert body =~
                 "name: Runtime check #{kind} - stop\n        if: always()\n        run: scripts/ci/image-runtime-check.sh stop #{kind}"
      end
    end

    test "validates the fixture target file before any image build (feature 056)", %{body: body} do
      assert body =~ "name: Validate fixture target file\n"

      assert body =~
               ~s(run: python3 -I scripts/target_file.py check --repo "$GITHUB_WORKSPACE/test/fixtures/ci_target" --print-capabilities)

      {validate, _} = :binary.match(body, "Validate fixture target file")
      {bake, _} = :binary.match(body, "docker buildx bake")
      assert validate < bake
    end

    test "runs every fixture step in order with the exact commands (feature 056)", %{body: body} do
      steps = [
        {"Validate fixture target file", "python3 -I scripts/target_file.py check"},
        {"Fixture target image - build",
         ~s(scripts/ci/image-runtime-check.sh build fixture "$GITHUB_WORKSPACE/test/fixtures/ci_target" autonomous-release:ci)},
        {"Runtime check fixture - start", "image-runtime-check.sh start fixture"},
        {"Runtime check fixture - entrypoint", "image-runtime-check.sh entrypoint fixture"},
        {"Runtime check fixture - browsers", "image-runtime-check.sh browsers fixture"},
        {"Runtime check fixture - display", "image-runtime-check.sh display fixture"},
        {"Runtime check fixture - viewer", "image-runtime-check.sh viewer fixture"},
        {"Runtime check fixture - manager",
         "image-runtime-check.sh manager fixture fixture-tool"},
        {"Runtime check fixture - package", "image-runtime-check.sh package fixture jq"},
        {"Runtime check fixture - docker", "image-runtime-check.sh docker fixture"},
        {"Runtime check fixture - stop", "image-runtime-check.sh stop fixture"}
      ]

      offsets =
        for {name, run} <- steps do
          assert body =~ "name: #{name}\n", "missing step #{name}"
          assert body =~ run, "step #{name} lacks `#{run}`"
          {off, _} = :binary.match(body, "name: #{name}\n")
          off
        end

      assert offsets == Enum.sort(offsets), "fixture steps are out of order"
    end

    test "the fixture is validated before it is built (feature 056)", %{body: body} do
      {validate, _} = :binary.match(body, "Validate fixture target file")
      {build, _} = :binary.match(body, "image-runtime-check.sh build fixture")
      assert validate < build
    end

    test "the fixture build uses the default builder and no cache (feature 056)", %{body: body} do
      [step] =
        Enum.filter(
          String.split(body, ~r/^      - /m, trim: true),
          &String.starts_with?(&1, "name: Fixture target image - build")
        )

      assert step =~ "BUILDX_BUILDER: default"

      for bad <- ["cache-from", "cache-to", "--cache", "actions/cache"] do
        refute step =~ bad, "fixture build step mentions #{bad}"
      end
    end

    test "the fixture stop step always runs (feature 056)", %{body: body} do
      assert body =~
               "name: Runtime check fixture - stop\n        if: always()\n        run: scripts/ci/image-runtime-check.sh stop fixture"
    end

    test "manager tool and package arguments match the fixture file (feature 056)", %{body: body} do
      toml = File.read!("test/fixtures/ci_target/.autonomous.toml")
      assert [_, apt] = Regex.run(~r/^apt\s*=\s*\["([^"]+)"\]/m, toml)
      assert [_, path] = Regex.run(~r/^files\s*=\s*\["bin\/([^"]+)"\]/m, toml)

      assert body =~ "image-runtime-check.sh package fixture #{apt}\n"
      assert body =~ "image-runtime-check.sh manager fixture #{path}\n"
    end

    test "no --network value other than none in any run line", %{text: text} do
      for [_, value] <- Regex.scan(~r/--network[ =](\S+)/, text) do
        assert value == "none"
      end
    end
  end

  describe "publish job" do
    setup do
      text = read!(@ci)
      {:ok, text: text, body: job_body(text, "publish")}
    end

    test "packages: write appears only in publish and retention.yml", %{text: text, body: body} do
      assert body, "ci.yml has no job `publish`"
      assert body =~ "packages: write"
      refute String.replace(text, body, "") =~ "packages: write"

      for {path, t} <- all_text(), path not in [@ci, @retention] do
        refute t =~ "packages: write", "#{path} grants packages: write"
      end

      assert read!(@retention) =~ "packages: write"
    end

    test "publish runs on push only, after every gate", %{body: body} do
      assert body =~ ~r/^\s+if: github\.event_name == 'push'\s*$/m
      assert body =~ "needs: [compile, format, test, images]"
    end

    test "registry login lives only in publish and uses the workflow token", %{
      text: text,
      body: body
    } do
      assert body =~ "docker login ghcr.io"
      refute String.replace(text, body, "") =~ "docker login"

      for {path, t} <- all_text(), path != @ci do
        refute t =~ "docker login", "#{path} logs in to a registry"
      end

      assert body =~ "REGISTRY_TOKEN: ${{ secrets.GITHUB_TOKEN }}"
      assert body =~ "--password-stdin"
    end

    test "no secret other than the workflow token and none as a build argument" do
      for {path, t} <- all_text(), [_, name] <- Regex.scan(~r/secrets\.([A-Za-z0-9_]+)/, t) do
        assert name == "GITHUB_TOKEN", "#{path} references secrets.#{name}"
      end

      for {path, t} <- all_text() do
        refute t =~ "--build-arg", "#{path} passes a build argument"
        refute t =~ "build-args", "#{path} passes build-args"
      end
    end

    test "builds without provenance or sbom attestations", %{body: body} do
      assert body =~ "--provenance=false"
      assert body =~ "--sbom=false"
    end

    test "publishes through the guarded script and checks the version before building", %{
      body: body
    } do
      assert body =~ "scripts/ci/publish-images.sh"
      assert body =~ "registry.py version --mix mix.exs"

      {check, _} = :binary.match(body, "registry.py version")
      {build, _} = :binary.match(body, "docker buildx bake")
      assert check < build
    end

    test "publish and every other workflow never mention the fixture (feature 056)", %{
      body: body
    } do
      for word <- ["fixture", "ci_target", "autonomous-target-"] do
        refute body =~ word, "publish mentions #{word}"

        for {path, t} <- all_text(), path != @ci do
          refute t =~ word, "#{path} mentions #{word}"
        end
      end
    end

    test "only stop steps use if: always()", %{body: body} do
      for step <- String.split(body, ~r/^      - /m, trim: true), step =~ "if: always()" do
        assert step =~ "image-runtime-check.sh stop"
      end
    end
  end

  describe "minimal base checks (feature 057)" do
    setup do
      text = read!(@ci)
      {:ok, text: text, images: job_body(text, "images"), publish: job_body(text, "publish")}
    end

    test "images runs minimal for release and release-any, after entrypoint, before identity",
         %{images: body} do
      for kind <- ~w(release release-any) do
        assert body =~ "name: Runtime check #{kind} - minimal\n"
        assert body =~ ~r/image-runtime-check\.sh minimal #{kind}$/m

        {entry, _} = :binary.match(body, "name: Runtime check #{kind} - entrypoint\n")
        {minimal, _} = :binary.match(body, "name: Runtime check #{kind} - minimal\n")
        {identity, _} = :binary.match(body, "name: Runtime check #{kind} - identity\n")
        assert entry < minimal and minimal < identity
      end
    end

    test "publish runs minimal for release only, after its entrypoint", %{publish: body} do
      assert body =~ ~r/image-runtime-check\.sh minimal release$/m
      refute body =~ "minimal release-any"

      {entry, _} = :binary.match(body, "name: Runtime check release - entrypoint\n")
      {minimal, _} = :binary.match(body, "name: Runtime check release - minimal\n")
      assert entry < minimal
    end

    test "minimal is never run for any other kind", %{text: text} do
      kinds = for [_, k] <- Regex.scan(~r/image-runtime-check\.sh minimal (\S+)/, text), do: k
      assert kinds != []
      assert Enum.all?(kinds, &(&1 in ~w(release release-any)))
    end
  end

  describe "capability checks are fixture-only (feature 057)" do
    setup do
      text = read!(@ci)
      {:ok, text: text, images: job_body(text, "images"), publish: job_body(text, "publish")}
    end

    test "browsers, display and viewer run only for the fixture kind", %{text: text} do
      kinds =
        for [_, step, kind] <-
              Regex.scan(~r/image-runtime-check\.sh (browsers|display|viewer) (\S+)/, text),
            do: {step, kind}

      assert Enum.sort(kinds) == [
               {"browsers", "fixture"},
               {"display", "fixture"},
               {"viewer", "fixture"}
             ]
    end

    test "publish runs no capability check", %{publish: body} do
      for step <- ~w(browsers display viewer) do
        refute body =~ "image-runtime-check.sh #{step}"
      end
    end

    test "fixture steps are unchanged and in the images job", %{images: body} do
      for step <-
            ~w(start entrypoint browsers display viewer stop) do
        assert body =~ "name: Runtime check fixture - #{step}\n"
      end

      for name <- ["manager", "package", "docker"] do
        assert body =~ "name: Runtime check fixture - #{name}\n"
      end

      assert body =~ "name: Fixture target image - build\n"
    end
  end

  describe "publish summary (feature 057)" do
    test "no variants report step and no variants text anywhere in ci.yml" do
      text = read!(@ci)
      refute text =~ "Report published and local-only variants"

      for word <- ["Image variants", "local-only", "web, desktop, docker"] do
        refute text =~ word, "ci.yml still mentions #{word}"
      end
    end
  end

  describe "retention.yml" do
    setup do
      {:ok, text: read!(@retention)}
    end

    test "runs on a schedule and on manual dispatch with a dry-run default", %{text: text} do
      assert text =~ ~r/^  schedule:/m
      assert text =~ ~r/^  workflow_dispatch:/m
      assert text =~ ~r/dry_run:\n(?:\s+.+\n)*?\s+default: true/
      assert text =~ "type: boolean"
    end

    test "serialises runs and never cancels one midway", %{text: text} do
      assert text =~ ~r/^concurrency:\n  group: retention\n  cancel-in-progress: false/m
    end

    test "limits the token and applies only on schedule or an explicit dry_run=false", %{
      text: text
    } do
      assert text =~ ~r/^permissions:\n  contents: read\n  packages: write\n/m
      assert text =~ "inputs.dry_run == false"
      assert text =~ "github.event_name == 'schedule'"
      assert text =~ "--package autonomous-release --package autonomous-engine"
      assert text =~ "--max-age-days 30"
    end
  end

  describe "mix-setup action" do
    test "cache key has no restore-keys and names the toolchain and lockfile" do
      text = read!(@mix_setup)
      refute text =~ "restore-keys"
      assert text =~ "hashFiles('mise.toml')"
      assert text =~ "hashFiles('mix.lock')"
      assert text =~ "inputs.mix-env"
    end

    test "installs the toolchain from mise.toml and retries cleanly once" do
      text = read!(@mix_setup)
      assert text =~ "mise install"
      assert text =~ "sha256sum -c"
      assert text =~ "rm -rf deps _build"
    end
  end
end
