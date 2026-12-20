defmodule Autonomous.DeferralGuard do
  @moduledoc """
  Decides which `[deferred: …]` markers of a `test` report may stand (feature 072, FR-015–FR-017,
  research R4). Verify-after-merge is for checks that cannot be observed before merge; a check the
  declared environment could have run must not be deferred.

  Pure. The only edge — reading the committed manifests — is `DeferralGuard.Scan`; here
  `manifests` is `[{file, text}]` or `:unreadable`, and unreadable is read as "cannot prove the
  environment lacks it": an `environment` deferral is then refused.

  Capability knowledge is the 067 registry (`Autonomous.Capability`), never a second list.
  """

  alias Autonomous.Capability
  alias Autonomous.DeclaredEnvironment.Capabilities

  @type refusal ::
          :malformed
          | :reproduction_or_regression
          | :unknown_category
          | :no_subject
          | {:declared_capability, Capability.name()}
          | {:project_dependency, String.t()}

  @type manifests :: [{String.t(), String.t()}] | :unreadable

  @type deferred :: %{
          check: String.t(),
          category: atom() | String.t() | nil,
          subject: String.t() | nil,
          reason: String.t(),
          accepted?: boolean(),
          refusal: refusal() | nil
        }

  @categories [:ci, :production, :repeated_runs, :external_service, :environment]

  @doc """
  One deferred check per row of `bug` that carries a `[deferred: …]` marker, each marked accepted
  or refused with the reason (the `deferred` signal of `Bugfix.next/3`).
  """
  @spec evaluate(map(), Capabilities.t() | nil, manifests()) :: [deferred()]
  def evaluate(%{checks: checks}, caps, manifests) do
    for %{deferral: deferral} = row <- checks, deferral != nil do
      entry(row, deferral, accept(row, deferral, caps, manifests))
    end
  end

  def evaluate(_bug, _caps, _manifests), do: []

  @doc """
  Whether a deferral may stand, for the row it is on: `:accepted` or `{:refused, refusal}`.
  """
  @spec accept(map(), map() | {:malformed, String.t()}, Capabilities.t() | nil, manifests()) ::
          :accepted | {:refused, refusal()}
  def accept(_row, {:malformed, _raw}, _caps, _manifests), do: {:refused, :malformed}

  def accept(%{kind: kind}, _deferral, _caps, _manifests)
      when kind in [:reproduction, :regression],
      do: {:refused, :reproduction_or_regression}

  def accept(_row, %{category: category}, _caps, _manifests) when category not in @categories,
    do: {:refused, :unknown_category}

  def accept(_row, %{category: :environment, subject: subject}, caps, manifests),
    do: environment(subject, caps, manifests)

  def accept(_row, %{category: _post_merge}, _caps, _manifests), do: :accepted

  # The container engine can bring up any service (a database, a queue): with `docker` on no
  # `environment` deferral stands, whatever its subject. Then the 067 aliases, then the project's
  # own dependencies.
  defp environment(subject, _caps, _manifests) when subject in [nil, ""],
    do: {:refused, :no_subject}

  defp environment(subject, caps, manifests) do
    if :docker in Capability.on(caps),
      do: {:refused, {:declared_capability, :docker}},
      else: environment_alias(subject, caps, manifests)
  end

  defp environment_alias(subject, caps, manifests) do
    case Capability.match(subject, caps) do
      {:ok, cap} -> {:refused, {:declared_capability, cap}}
      :none -> environment_dependency(subject, manifests)
    end
  end

  defp environment_dependency(_subject, :unreadable),
    do: {:refused, {:project_dependency, "(manifests unreadable)"}}

  defp environment_dependency(subject, manifests) do
    case dependency_file(subject, manifests) do
      nil -> :accepted
      file -> {:refused, {:project_dependency, file}}
    end
  end

  # Case-insensitive whole-word match of the subject in a committed manifest's name or text.
  defp dependency_file(subject, manifests) do
    pattern = word_pattern(subject)

    Enum.find_value(manifests, fn {file, text} ->
      if Regex.match?(pattern, file <> "\n" <> text), do: file
    end)
  end

  defp word_pattern(subject) do
    body = subject |> String.split() |> Enum.map_join("\\s+", &Regex.escape/1)
    Regex.compile!("(?<![A-Za-z0-9_])" <> body <> "(?![A-Za-z0-9_])", "iu")
  end

  defp entry(row, %{category: category, subject: subject, reason: reason}, verdict),
    do: %{
      check: row.check,
      category: category,
      subject: subject,
      reason: reason,
      accepted?: verdict == :accepted,
      refusal: refusal(verdict)
    }

  defp entry(row, {:malformed, raw}, verdict),
    do: %{
      check: row.check,
      category: nil,
      subject: nil,
      reason: raw,
      accepted?: false,
      refusal: refusal(verdict)
    }

  defp refusal(:accepted), do: nil
  defp refusal({:refused, why}), do: why
end
