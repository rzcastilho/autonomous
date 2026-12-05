defmodule Autonomous.InitNoInferenceGuardTest do
  @moduledoc """
  Feature 061 (SC-006, T045): the `init` path contains no inference code. The orchestrator never
  scans the target to decide what the file says; only the agent reads the repository. Mechanical
  rules over `lib/autonomous/init/*.ex` and `scripts/target_init.py`.
  """
  use ExUnit.Case, async: true

  @root Path.expand("..", __DIR__) |> Path.dirname()
  @banned_file ~w(read read! stream! ls ls! exists?)a

  defp init_sources do
    for path <- Path.wildcard(Path.join(@root, "lib/autonomous/init/*.ex")),
        do: {Path.relative_to(path, @root), File.read!(path)}
  end

  defp calls(src) do
    {:ok, ast} = Code.string_to_quoted(src)

    {_, acc} =
      Macro.prewalk(ast, [], fn
        {{:., _, [{:__aliases__, _, mod}, fun]}, meta, args} = node, acc when is_list(args) ->
          {node, [{mod, fun, Macro.to_string(args), meta[:line]} | acc]}

        node, acc ->
          {node, acc}
      end)

    Enum.reverse(acc)
  end

  test "init modules exist" do
    assert length(init_sources()) >= 5
  end

  test "(a) no target-scanning File/Path call except on the state directory" do
    for {file, src} <- init_sources(),
        file != "lib/autonomous/init/files.ex",
        {mod, fun, args, line} <- calls(src),
        (mod == [:File] and fun in @banned_file) or (mod == [:Path] and fun == :wildcard) do
      assert args =~ "state_dir",
             "#{file}:#{line} calls #{Enum.join(mod, ".")}.#{fun} on a path not built from state_dir"
    end
  end

  test "(a) Init.Files is the one funnel and takes only paths its callers build" do
    {files, src} = Enum.find(init_sources(), &(elem(&1, 0) =~ "files.ex"))
    reads = for {[:File], f, _, _} <- calls(src), f in @banned_file, do: f
    assert reads == [:read], "#{files} reads only through File.read"

    for {file, src} <- init_sources(),
        file != "lib/autonomous/init/files.ex",
        {[:Files], fun, args, line} <- calls(src),
        fun in [:read_json, :write_json] do
      assert args =~ "state_dir", "#{file}:#{line} Files.#{fun} path is not under state_dir"
    end
  end

  test "(c) target access in Elixir is only git" do
    for {file, src} <- init_sources(),
        {[:System], :cmd, args, line} <- calls(src) do
      assert String.trim_leading(args) =~ ~r/^\[\s*"git"/,
             "#{file}:#{line} runs a command other than git"
    end

    for {file, src} <- init_sources() do
      refute src =~ ~r/:os\.cmd|Port\.open|System\.shell/, "#{file} spawns a non-git process"
    end
  end

  test "(d) Autonomous.Init.* never touches Autonomous.Store" do
    for {file, src} <- init_sources() do
      refute src =~ ~r/Autonomous\.Store|alias Autonomous\.\{[^}]*\bStore\b|Mnesia/,
             "#{file} references the store"
    end
  end

  @py """
  import ast, json, sys
  tree = ast.parse(open(sys.argv[1]).read())
  bad = []
  funcs = {}
  for fn in ast.walk(tree):
      if isinstance(fn, ast.FunctionDef):
          for n in ast.walk(fn):
              funcs.setdefault(id(n), fn.name)
  def attr(n):
      return (n.value.id, n.attr) if isinstance(n, ast.Attribute) and isinstance(n.value, ast.Name) else None
  def is_call(n, name):
      return isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and n.func.id == name
  listdirs = []
  for n in ast.walk(tree):
      if isinstance(n, (ast.Import, ast.ImportFrom)):
          mods = [a.name for a in n.names] + ([n.module] if isinstance(n, ast.ImportFrom) else [])
          if any(m == 'glob' or m.startswith('glob.') for m in mods):
              bad.append(f"line {n.lineno}: imports glob")
      if isinstance(n, ast.Attribute):
          if n.attr in ('walk', 'scandir', 'iterdir', 'glob', 'rglob'):
              bad.append(f"line {n.lineno}: .{n.attr}")
          if n.attr == 'listdir':
              listdirs.append(funcs.get(id(n)))
      if is_call(n, 'open'):
          fn = funcs.get(id(n))
          arg = n.args[0]
          if fn in ('write_json', 'read_json', 'sha256_or_absent'):
              continue
          if fn == 'cmd_feedback' and isinstance(arg, ast.Name):
              continue
          # Feature 062 (constitution 15.0.0, Principle III limit 1): `body` reads the proposed
          # file from its own worktree to describe it, and writes its temp file; nothing else.
          if fn == 'cmd_body':
              if isinstance(arg, ast.Name) and arg.id == 'tmp':
                  continue
              if (isinstance(arg, ast.Call) and isinstance(arg.func, ast.Attribute)
                      and arg.func.attr == 'join' and isinstance(arg.args[-1], ast.Name)
                      and arg.args[-1].id == 'TARGET_FILE'):
                  continue
          bad.append(f"line {n.lineno}: open() in {fn}")
      if is_call(n, 'read_json') or is_call(n, 'write_json'):
          a = n.args[0]
          if not is_call(a, 'state_path'):
              bad.append(f"line {n.lineno}: {n.func.id} path not from state_path")
      if is_call(n, 'sha256_or_absent'):
          if funcs.get(id(n)) != 'gitdir_files':
              bad.append(f"line {n.lineno}: sha256_or_absent outside gitdir_files")
  if listdirs != ['gitdir_files']:
      bad.append(f"os.listdir sites: {listdirs}")
  # cmd_feedback's open() names must come from state_path / name + suffix
  for fn in ast.walk(tree):
      if isinstance(fn, ast.FunctionDef) and fn.name == 'cmd_feedback':
          for n in ast.walk(fn):
              if isinstance(n, ast.Assign) and isinstance(n.targets[0], ast.Name):
                  v = n.value
                  ok = is_call(v, 'state_path') or (isinstance(v, ast.BinOp) and isinstance(v.left, ast.Name))
                  if n.targets[0].id in ('captured', 'path', 'tmp') and not ok:
                      bad.append(f"line {n.lineno}: cmd_feedback {n.targets[0].id} not from state_path")
  print(json.dumps(bad))
  """

  test "(b) target_init.py walks no directory and opens only state or git control files" do
    {out, 0} =
      System.cmd("python3", ["-I", "-c", @py, Path.join(@root, "scripts/target_init.py")],
        env: [{"PYTHONDONTWRITEBYTECODE", "1"}]
      )

    assert Jason.decode!(out) == []
  end

  test "(b) the guard catches a planted scan" do
    dir = Path.join(System.tmp_dir!(), "init-guard-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    bad = Path.join(dir, "bad.py")

    File.write!(bad, """
    import os
    def gitdir_files(c):
        return os.listdir(c)
    def other(r):
        return list(os.walk(r))
    def snoop(p):
        return open(p).read()
    """)

    {out, 0} =
      System.cmd("python3", ["-I", "-c", @py, bad], env: [{"PYTHONDONTWRITEBYTECODE", "1"}])

    flagged = Jason.decode!(out)
    assert Enum.any?(flagged, &(&1 =~ ".walk"))
    assert Enum.any?(flagged, &(&1 =~ "open() in snoop"))
  end
end
