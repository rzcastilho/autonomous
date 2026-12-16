defmodule Autonomous.SessionRequest do
  @moduledoc """
  What the orchestrator asks of one harness session (feature 065, `data-model.md`
  `SessionRequest`). Pure struct, built by `Autonomous.PhaseRequest`, consumed only by
  `Autonomous.Harness`.

  No turn limit, tool list, permission mode, session id or settings field exists: the
  v3 contract carries none of them (see `docs/harness-contract.md`).
  """

  alias Autonomous.HarnessCatalog

  @enforce_keys [:prompt, :cwd, :model, :deadline_ms, :phase]
  defstruct prompt: nil,
            cwd: nil,
            model: nil,
            env: %{},
            deadline_ms: nil,
            phase: nil,
            harness: nil

  @type t :: %__MODULE__{
          prompt: String.t(),
          cwd: Path.t(),
          model: String.t(),
          env: %{String.t() => String.t() | false},
          deadline_ms: pos_integer(),
          phase: atom(),
          harness: String.t()
        }

  @doc """
  Build a request; raises `ArgumentError` on an empty prompt or a bad deadline. `harness`
  (feature 066) names the catalog harness the session runs on; absent, it is the built-in
  default. It selects the provider and the description and is never sent to the harness.
  """
  @spec new!(keyword() | map()) :: t()
  def new!(attrs) do
    req = struct!(__MODULE__, attrs)
    req = %{req | harness: req.harness || HarnessCatalog.default_name()}

    if not (is_binary(req.prompt) and String.trim(req.prompt) != ""),
      do: raise(ArgumentError, "session request prompt must be a non-empty string")

    if not (is_integer(req.deadline_ms) and req.deadline_ms > 0),
      do: raise(ArgumentError, "session request deadline_ms must be a positive integer")

    req
  end
end
