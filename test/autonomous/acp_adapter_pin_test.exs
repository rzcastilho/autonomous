defmodule Autonomous.AcpAdapterPinTest do
  # 065 FR-015: the adapter version installed in the image is the version the harness
  # pins in its Claude provider profile. A harness bump that moves the pin fails here
  # until the Dockerfile follows.
  use ExUnit.Case, async: true

  @dockerfile Path.expand("../../Dockerfile", __DIR__)
  @adapter Path.expand("../../deps/jido_harness/lib/jido_harness/adapters/claude.ex", __DIR__)

  test "Dockerfile CLAUDE_AGENT_ACP_VERSION equals the harness Claude adapter pin" do
    [_, docker] = Regex.run(~r/^ARG CLAUDE_AGENT_ACP_VERSION=(\S+)$/m, File.read!(@dockerfile))

    [_, harness] =
      Regex.run(~r/"@agentclientprotocol\/claude-agent-acp@([^"]+)"/, File.read!(@adapter))

    assert docker == harness,
           "Dockerfile pins claude-agent-acp #{docker}, the harness adapter pins #{harness}"
  end

  test "Dockerfile installs the adapter package from that ARG" do
    assert File.read!(@dockerfile) =~
             ~s(npm install -g "@agentclientprotocol/claude-agent-acp@${CLAUDE_AGENT_ACP_VERSION}")
  end
end
