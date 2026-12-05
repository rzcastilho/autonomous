defmodule Autonomous.PromptTermsCoverageTest do
  # Feature 066, T015 / contracts/harness-description.md: every placeholder a prompt uses is
  # defined by every harness, and a converted prompt names no tool outside a placeholder.
  use ExUnit.Case, async: true

  alias Autonomous.{HarnessCatalog, PromptText}

  @prompts Path.expand("../../priv/prompts", __DIR__)
  # Prompts whose tool words / invocations were converted to placeholders (T014).
  @converted ~w(analyze_remediation attachments describe headless_rule)

  defp packs, do: Path.wildcard(Path.join(@prompts, "*.md"))

  test "every placeholder of every prompt pack exists in every catalog description" do
    used =
      for path <- packs(), key <- PromptText.placeholders(File.read!(path)), uniq: true, do: key

    assert used != []

    for d <- HarnessCatalog.all(), key <- used do
      assert Map.has_key?(d.prompt_terms, key),
             "harness #{d.name}: prompt_terms lacks #{key}"
    end
  end

  test "every converted prompt renders for every harness with no placeholder left" do
    for d <- HarnessCatalog.all(), name <- @converted do
      text = Autonomous.Prompts.render(name, d.name)
      assert PromptText.placeholders(text) == [], "#{name} on #{d.name}"
      refute text =~ "{{tool:", "#{name} on #{d.name}"
      refute text =~ "{{invoke:", "#{name} on #{d.name}"
    end
  end

  test "a converted prompt names no tool of any harness outside a placeholder" do
    tools =
      for d <- HarnessCatalog.all(),
          "tool:" <> tool <- Map.keys(d.prompt_terms),
          uniq: true,
          do: tool

    assert "Bash" in tools

    for name <- @converted, tool <- tools do
      text = File.read!(Path.join(@prompts, name <> ".md"))
      bare = Regex.replace(~r/\{\{(?:tool|invoke):[^}]*\}\}/, text, "")
      refute Regex.match?(~r/\b#{tool}\b/, bare), "#{name}.md names #{tool} outside a placeholder"
    end
  end

  test "no converted prompt spells a skill invocation outside a placeholder" do
    for name <- @converted do
      bare =
        Regex.replace(
          ~r/\{\{(?:tool|invoke):[^}]*\}\}/,
          File.read!(Path.join(@prompts, name <> ".md")),
          ""
        )

      refute bare =~ "/speckit", "#{name}.md"
      refute bare =~ "$speckit", "#{name}.md"
    end
  end

  test "an unknown placeholder is an error, not passed through" do
    d = HarnessCatalog.fetch!("stub")

    assert_raise ArgumentError, ~r/\{\{tool:Nope\}\} is not defined by harness stub/, fn ->
      PromptText.render("use {{tool:Nope}}", d)
    end
  end

  test "the stub renders its own words, claude renders today's" do
    text = "{{tool:Bash}} and {{tool:Read}}; {{invoke:analyze}}; {{LIST}}"

    assert PromptText.render(text, HarnessCatalog.fetch!("claude")) ==
             "Bash and Read; /speckit.analyze; {{LIST}}"

    assert PromptText.render(text, HarnessCatalog.fetch!("stub")) ==
             "shell and read_file; $speckit-analyze; {{LIST}}"
  end
end
