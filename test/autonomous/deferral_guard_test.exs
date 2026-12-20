defmodule Autonomous.DeferralGuardTest do
  @moduledoc """
  Feature 072 (T039, FR-015–FR-017, SC-004): which deferrals the environment lets stand.
  """
  use ExUnit.Case, async: true

  alias Autonomous.{BugReport, DeferralGuard}
  alias Autonomous.DeclaredEnvironment.Capabilities

  @fixtures Path.expand("../fixtures/bug_reports", __DIR__)

  defp bug(name) do
    {:ok, bug} = @fixtures |> Path.join(name <> ".md") |> File.read!() |> BugReport.parse_test()
    bug
  end

  defp evaluate(name, caps \\ %Capabilities{}, manifests \\ []),
    do: DeferralGuard.evaluate(bug(name), caps, manifests)

  describe "post-merge categories" do
    test "ci is accepted" do
      assert [
               %{
                 check: "CI leg duration under 10 min",
                 category: :ci,
                 accepted?: true,
                 refusal: nil
               }
             ] = evaluate("test_deferred_ci")
    end

    for category <- ~w(production repeated-runs external-service) do
      test "#{category} is accepted" do
        report = %{
          checks: [
            %{
              check: "Soak",
              result: :not_run,
              kind: :other,
              fix_tests: [],
              deferral: %{
                category: String.to_atom(String.replace(unquote(category), "-", "_")),
                subject: nil,
                reason: "later"
              }
            }
          ]
        }

        assert [%{accepted?: true}] = DeferralGuard.evaluate(report, %Capabilities{}, [])
      end
    end

    test "a category outside the five is refused as unknown" do
      assert [%{accepted?: false, refusal: :unknown_category}] =
               evaluate("test_deferred_unknown_category")
    end

    test "a marker that does not match the grammar is refused as malformed" do
      assert [%{accepted?: false, refusal: :malformed, check: "CI leg duration under 10 min"}] =
               evaluate("test_deferred_malformed")
    end

    test "a deferral on reproduction is never accepted" do
      assert [%{check: "Reproduction (post-fix)", accepted?: false, refusal: refusal}] =
               evaluate("test_deferred_reproduction")

      assert refusal == :reproduction_or_regression
    end

    test "a report with no deferral yields none" do
      assert evaluate("test_verified") == []
    end
  end

  describe "environment deferrals" do
    test "docker on: every environment deferral is refused, whatever its subject (the r000021 database)" do
      docker = %Capabilities{docker: true}

      assert [%{accepted?: false, refusal: {:declared_capability, :docker}}] =
               evaluate("test_deferred_environment_postgres", docker)

      assert [%{accepted?: false, refusal: {:declared_capability, :docker}}] =
               evaluate("test_deferred_environment_docker", docker)

      assert [%{accepted?: false, refusal: {:declared_capability, :docker}}] =
               evaluate("test_deferred_environment_lockfile", docker)
    end

    test "docker off: a database no capability provides and no dependency names is accepted" do
      assert [%{accepted?: true, refusal: nil, subject: "postgres", category: :environment}] =
               evaluate("test_deferred_environment_postgres")
    end

    test "a multi-word 067 alias is refused through the registry, not a second list" do
      # `docker compose` is an alias of docker; with only `web` on it is not declared.
      assert [%{accepted?: true}] =
               evaluate("test_deferred_environment_docker", %Capabilities{web: "1.50.0"})
    end

    test "another capability that is on is refused through Capability.match/2" do
      report = %{
        checks: [
          %{
            check: "Browser flow",
            result: :not_run,
            kind: :other,
            fix_tests: [],
            deferral: %{category: :environment, subject: "chromium", reason: "no browser"}
          }
        ]
      }

      assert [%{accepted?: false, refusal: {:declared_capability, :web}}] =
               DeferralGuard.evaluate(report, %Capabilities{web: "1.50.0"}, [])

      assert [%{accepted?: true}] = DeferralGuard.evaluate(report, %Capabilities{}, [])
    end

    test "a subject a committed manifest or lockfile names is a project dependency" do
      manifests = [{"poetry.lock", "[[package]]\nname = \"requests\"\n"}]

      assert [%{accepted?: false, refusal: {:project_dependency, "poetry.lock"}}] =
               evaluate("test_deferred_environment_lockfile", %Capabilities{}, manifests)
    end

    test "the match is on whole words, case-insensitively, and reads the file name too" do
      subject = fn name ->
        evaluate("test_deferred_environment_lockfile", %Capabilities{}, [{"mix.lock", name}])
      end

      assert [%{accepted?: false}] = subject.("Poetry = 1")
      assert [%{accepted?: true}] = subject.("poetryish and unpoetry")

      assert [%{accepted?: false, refusal: {:project_dependency, "poetry.lock"}}] =
               evaluate("test_deferred_environment_lockfile", %Capabilities{}, [
                 {"poetry.lock", ""}
               ])
    end

    test "manifests that could not be read cannot prove the environment lacks it" do
      assert [%{accepted?: false, refusal: {:project_dependency, "(manifests unreadable)"}}] =
               evaluate("test_deferred_environment_lockfile", %Capabilities{}, :unreadable)
    end

    test "an environment deferral with no subject is refused" do
      report = %{
        checks: [
          %{
            check: "Thing",
            result: :not_run,
            kind: :other,
            fix_tests: [],
            deferral: %{category: :environment, subject: nil, reason: "missing"}
          }
        ]
      }

      assert [%{accepted?: false, refusal: :no_subject}] =
               DeferralGuard.evaluate(report, %Capabilities{}, [])
    end

    test "capabilities that are not known refuse nothing on their own account" do
      assert [%{accepted?: true}] = evaluate("test_deferred_environment_postgres", nil)
    end
  end

  test "SC-004: no environment deferral is accepted when the engine is declared (sweep)" do
    docker = %Capabilities{docker: true}

    for name <- ~w(test_deferred_environment_docker test_deferred_environment_postgres
                   test_deferred_environment_lockfile),
        subject <- [[], [{"x.lock", "unrelated"}], :unreadable] do
      assert Enum.all?(evaluate(name, docker, subject), &(not &1.accepted?)), name
    end
  end
end
