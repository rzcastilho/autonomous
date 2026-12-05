defmodule Autonomous.BaseAptPackagesGuardTest do
  @moduledoc """
  Text guards over the committed default package list (`scripts/apt/base-packages`)
  and its install step in the Dockerfile `base` stage. Hermetic: reads files only.
  """
  use ExUnit.Case, async: true

  @list "scripts/apt/base-packages"
  @dockerfile "Dockerfile"
  @record "/etc/autonomous/base-apt-packages"

  # Same grammar `scripts/target_file.py` enforces on `image.apt` (APT_RE; the wrapper
  # `--apt` flag is retired, feature 064).
  @package (fn ->
              [_, re] =
                Regex.run(
                  ~r/^APT_RE = re\.compile\(r"(.*)"\)$/m,
                  File.read!("scripts/target_file.py")
                )

              Regex.compile!(re)
            end).()

  defp packages do
    @list
    |> File.read!()
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))
  end

  test "every entry is one valid package name" do
    for line <- packages() do
      assert line =~ @package, "#{@list}: invalid package name #{inspect(line)}"
    end
  end

  test "no package is listed twice" do
    pkgs = packages()
    dups = pkgs -- Enum.uniq(pkgs)
    assert dups == [], "#{@list}: duplicated #{inspect(Enum.uniq(dups))}"
  end

  test "carries the C toolchain and make" do
    assert "build-essential" in packages()
    assert "make" in packages()
  end

  test "the base stage copies the list and installs it" do
    base = stage_body(File.read!(@dockerfile), "base")

    assert base =~ "COPY --chmod=0644 #{@list} #{@record}"

    # `COPY --chmod` gives the parent directories it creates the file mode; the
    # directory must exist (0755) before the copy or no user can read it.
    [before_copy | _] = String.split(base, "COPY --chmod=0644 #{@list}")
    assert before_copy =~ "mkdir -p /etc/autonomous && chmod 0755 /etc/autonomous"
    assert base =~ ~r/apt-get install -y --no-install-recommends \$pkgs/

    refute base =~ ~r/\$pkgs[^\n]*\|\|\s*true/,
           "the install must fail the build on a bad package"
  end

  test "the Dockerfile has no extra-package block or record (feature 064)" do
    dockerfile = File.read!(@dockerfile)
    refute dockerfile =~ "EXTRA_APT_PACKAGES"
    refute dockerfile =~ "/etc/autonomous/apt-packages"
  end

  test "the build context does not exclude the list" do
    ignored =
      ".dockerignore"
      |> File.read!()
      |> String.split("\n")
      |> Enum.map(&String.trim/1)

    for pattern <- ["scripts", "scripts/", "scripts/apt", "scripts/apt/", @list] do
      refute pattern in ignored, ".dockerignore excludes #{pattern}"
    end
  end

  # Text of one Dockerfile stage (from its FROM line to the next FROM).
  defp stage_body(dockerfile, stage) do
    [_, body] =
      Regex.run(~r/^FROM\s+\S+\s+AS\s+#{stage}[ \t]*$(.*?)(?=^FROM\s|\z)/ms, dockerfile)

    body
  end
end
