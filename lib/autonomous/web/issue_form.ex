defmodule Autonomous.Web.IssueForm do
  @moduledoc """
  Pure logic of the Trigger form's `issue` field (feature 051, FR-017/FR-018).

  `validate/1` judges what was typed without any network. `change/2` and
  `result/3` are the preview state machine `TriggerLive` drives: a valid,
  changed reference asks for an async read; a result for a reference that is no
  longer the field value is dropped. No LiveView, no IO.
  """

  alias Autonomous.{IssueRef, Report}

  @type preview ::
          :none
          | {:reading, pos_integer()}
          | {:ok, %{id: String.t(), slug: String.t(), issue: pos_integer()}}
          | {:error, String.t()}

  @type t :: %{input: String.t(), error: String.t() | nil, preview: preview()}

  @doc "Empty field."
  @spec init() :: t()
  def init, do: %{input: "", error: nil, preview: :none}

  @doc "Judge a typed value: `:blank`, a parsed reference, or a formatted field error."
  @spec validate(String.t() | nil) :: :blank | {:ok, IssueRef.t()} | {:error, String.t()}
  def validate(value) do
    if blank?(value) do
      :blank
    else
      case IssueRef.parse(value) do
        {:ok, ref} -> {:ok, ref}
        {:error, reason} -> {:error, Report.format_reason({:issue, reason})}
      end
    end
  end

  @doc """
  The field changed to `raw`. Returns the next state and an effect:
  `{:read, input}` when a preview read should start, `:none` otherwise (blank,
  invalid, or the same reference as before).
  """
  @spec change(t(), String.t() | nil) :: {t(), :none | {:read, String.t()}}
  def change(state, raw) do
    input = String.trim(raw || "")

    cond do
      input == state.input and not retryable?(state) ->
        {state, :none}

      true ->
        case validate(input) do
          :blank ->
            {init(), :none}

          {:error, message} ->
            {%{input: input, error: message, preview: :none}, :none}

          {:ok, ref} ->
            {%{input: input, error: nil, preview: {:reading, number(ref)}}, {:read, input}}
        end
    end
  end

  # A failed read is retried when the same valid reference is submitted again.
  defp retryable?(%{error: nil, preview: {:error, _}}), do: true
  defp retryable?(_), do: false

  @doc """
  A preview read for `input` came back. Dropped (state unchanged) when `input`
  is no longer the field value.
  """
  @spec result(t(), String.t(), term()) :: t()
  def result(%{input: input} = state, input, {:ok, %{issue: _} = preview}),
    do: %{state | preview: {:ok, preview}}

  def result(%{input: input} = state, input, {:error, reason}),
    do: %{state | preview: {:error, Report.format_reason(reason)}}

  def result(%{input: input} = state, input, _other),
    do: %{state | preview: {:error, "could not read the issue"}}

  def result(state, _stale_input, _result), do: state

  @doc "True when the field holds a non-blank value."
  @spec active?(t()) :: boolean()
  def active?(%{input: input}), do: input != ""

  @doc "`reading issue #N…` while a read is pending."
  @spec reading_label(t()) :: String.t() | nil
  def reading_label(%{preview: {:reading, n}}), do: "reading issue ##{n}…"
  def reading_label(_state), do: nil

  defp number({:number, n}), do: n
  defp number({:url, _repo, n}), do: n

  defp blank?(nil), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
end
