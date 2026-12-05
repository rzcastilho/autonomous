defmodule Autonomous.Init.Runtime do
  @moduledoc """
  The session stack and nothing else (feature 061, research R2).

  `init` runs a recorded session without starting the `:autonomous`
  application, so no store, endpoint, Workers or Coordinator exists and no run
  record can be written (SC-007). The children are the ones
  `Autonomous.Application` starts for a session: the PubSub bus the recorder
  broadcasts on, the conversation registry and supervisor, and the session
  task supervisor.
  """

  use Supervisor

  @doc """
  Start the applications the stack needs, then the stack itself.

  `:phoenix_pubsub` is listed on its own: the recorder's `Autonomous.PubSub` runs on its `:pg`
  scope, and `jido_harness` v3 no longer pulls it in (the pre-065 adapter did), so without it
  the supervisor dies at start with "its application isn't started".
  """
  @spec boot() :: Supervisor.on_start()
  def boot do
    with {:ok, _} <- Application.ensure_all_started(:phoenix_pubsub),
         {:ok, _} <- Application.ensure_all_started(:jido_harness) do
      start_link()
    end
  end

  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts \\ []), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    children = [
      {Phoenix.PubSub, name: Autonomous.PubSub},
      {Registry, keys: :unique, name: Autonomous.ConversationRegistry},
      {DynamicSupervisor, name: Autonomous.ConversationSup, strategy: :one_for_one},
      {Task.Supervisor, name: Autonomous.SessionSup}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
