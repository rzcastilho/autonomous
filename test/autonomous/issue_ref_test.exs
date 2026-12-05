defmodule Autonomous.IssueRefTest do
  use ExUnit.Case, async: true

  alias Autonomous.IssueRef

  describe "parse/1" do
    test "number forms" do
      assert IssueRef.parse("42") == {:ok, {:number, 42}}
      assert IssueRef.parse("#42") == {:ok, {:number, 42}}
      assert IssueRef.parse(" #42 ") == {:ok, {:number, 42}}
      assert IssueRef.parse(42) == {:ok, {:number, 42}}
    end

    test "issue URL, with trailing slash, query and fragment" do
      repo = %{host: "github.com", owner: "Acme", repo: "Ledger"}
      assert IssueRef.parse("https://github.com/Acme/Ledger/issues/42") == {:ok, {:url, repo, 42}}

      assert IssueRef.parse("https://github.com/Acme/Ledger/issues/42/") ==
               {:ok, {:url, repo, 42}}

      assert IssueRef.parse("https://github.com/Acme/Ledger/issues/42?x=1#issuecomment-9") ==
               {:ok, {:url, repo, 42}}
    end

    test "pull request URL is refused without IO" do
      assert IssueRef.parse("https://github.com/acme/ledger/pull/7") ==
               {:error, {:pull_request, 7}}
    end

    test "malformed input" do
      for bad <- ["0", "#0", "12345678901", "abc", "", "  ", "4 2", "-3", "#", "owner/repo#4"] do
        assert IssueRef.parse(bad) == {:error, {:malformed, bad}}
      end

      assert IssueRef.parse(0) == {:error, {:malformed, "0"}}
      assert IssueRef.parse(nil) == {:error, {:malformed, ""}}

      assert IssueRef.parse("https://github.com/acme/ledger/issues/") ==
               {:error, {:malformed, "https://github.com/acme/ledger/issues/"}}
    end
  end

  describe "parse_remote/1" do
    test "https, ssh forms, .git and trailing slash" do
      want = {:ok, %{host: "github.com", owner: "acme", repo: "ledger"}}
      assert IssueRef.parse_remote("https://github.com/acme/ledger") == want
      assert IssueRef.parse_remote("https://github.com/acme/ledger.git") == want
      assert IssueRef.parse_remote("https://github.com/acme/ledger/") == want
      assert IssueRef.parse_remote("ssh://git@github.com/acme/ledger.git") == want
      assert IssueRef.parse_remote("git@github.com:acme/ledger.git") == want
      assert IssueRef.parse_remote("git@github.com:acme/ledger\n") == want
    end

    test "unsupported" do
      assert IssueRef.parse_remote("/srv/git/ledger.git") ==
               {:error, {:unsupported_remote, "/srv/git/ledger.git"}}

      assert IssueRef.parse_remote("https://github.com/only-owner") ==
               {:error, {:unsupported_remote, "https://github.com/only-owner"}}
    end
  end

  describe "same_repo?/2" do
    test "ignores case and .git; scheme was already dropped by parsing" do
      a = %{host: "GitHub.com", owner: "Acme", repo: "Ledger.git"}
      b = %{host: "github.com", owner: "acme", repo: "ledger"}
      assert IssueRef.same_repo?(a, b)
      refute IssueRef.same_repo?(a, %{b | owner: "other"})
      refute IssueRef.same_repo?(a, %{b | host: "ghe.example"})
    end
  end

  test "format_repo/1" do
    assert IssueRef.format_repo(%{host: "github.com", owner: "acme", repo: "ledger"}) ==
             "github.com/acme/ledger"
  end
end
