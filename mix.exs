defmodule Autonomous.MixProject do
  use Mix.Project

  def project do
    [
      app: :autonomous,
      version: "0.3.0",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      elixirc_options: [warnings_as_errors: true],
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      releases: releases()
    ]
  end

  # 031: the release image runs `bin/autonomous start` with no build toolchain at
  # runtime. Node name and cookie come from rel/env.sh.eex (set by the entrypoint).
  defp releases do
    [
      autonomous: [
        include_executables_for: [:unix],
        applications: [autonomous: :permanent]
      ]
    ]
  end

  # test/support carries shared test helpers (e.g. FakeArtifacts, which makes the
  # offline fake SDKs write the files the artifact gate checks for).
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger, :mnesia],
      mod: {Autonomous.Application, []}
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  #
  # The harness data-plane dep (jido_harness) is NOT on Hex as of 2026-07 — pinned to a
  # GitHub SHA. Bump deliberately; re-check Hex monthly. See docs/harness-contract.md.
  defp deps do
    [
      {:jido, "~> 2.2", override: true},
      # 065: jido_harness v3 (ACP), pinned to a `main` SHA (carries every provider; no
      # per-provider packages). Bump deliberately and re-run the observation test.
      {:jido_harness,
       github: "agentjido/jido_harness",
       ref: "f810a4ca58e4aa8e783c309fc6a2721c6112f60d",
       override: true},
      # 065: every hex jido/jido_signal 2.x caps zoi at 0.18; the harness needs ~> 0.19.
      # Override resolves it; the observation and the suite prove jido still works on it.
      {:zoi, "~> 0.19.0", override: true},
      {:stream_data, "~> 1.0", only: [:dev, :test]},
      # Control-plane console (008): Phoenix LiveView on Bandit. phoenix_pubsub
      # is already present transitively via jido_signal — promoted to a direct
      # dep since the console depends on it directly for ConsoleProjection.
      {:phoenix, "~> 1.7"},
      {:phoenix_live_view, "~> 1.0"},
      {:phoenix_pubsub, "~> 2.1"},
      {:bandit, "~> 1.0"},
      {:lazy_html, ">= 0.1.0", only: :test}
    ]
  end
end
