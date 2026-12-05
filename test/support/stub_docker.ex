defmodule Autonomous.StubDocker do
  @moduledoc """
  PATH shim standing in for `docker` (feature 041), following the pattern in
  `container_build_options_test.exs`.

  Every call is appended to a log (`args=<argv>`). `volume inspect/create/rm`,
  `ps -a`, `image inspect` and `run` are scripted through `opts`:

    * `:volumes`  - existing volume names (`volume inspect` succeeds for these)
    * `:labels`   - `%{volume_name => "k=v,k=v"}` returned by `volume inspect --format`
    * `:containers` - lines printed by `ps -a`
    * `:image`    - `false` makes `image inspect` fail (default succeeds)
    * `:run_exit` - exit status of `run` (default 0)
    * `:segment`  - instance segment printed for `compose ... identity` (default `t-1a2b`)
    * `:image_env` - JSON printed for `image inspect -f` (default none)
    * `:ls`       - lines printed for `volume ls`
    * `:engine_ls` - lines printed for `volume ls` filtered on `engine-storage` (feature 046)
    * `:volume_rm_exit` - exit status of `volume rm` (default 0)

  Feature 046 (container engine sidecar) adds, all defaulting to "healthy engine":

    * `:compose_version` - printed by `compose version --short` (default `2.30.0`)
    * `:missing_images`  - image names for which `image inspect` fails
    * `:client`          - exit status of the in-image client check
                           (`run ... command -v docker ...`), default 0
    * `:engine_up`       - `{exit, output}` of `compose ... up ... engine` (default `{0, ""}`)
    * `:engine_logs`     - printed by `compose ... logs ... engine`
    * `:agent_exit`      - exit code the agent container reports once started; makes
                           `compose ps -aq` / `inspect` / `logs` describe an exited
                           container so `wait_for_console` returns instead of polling
    * `:agent_logs`      - printed by the agent's `compose ... logs`
    * `:published`       - `%{container_id => "host:port"}` printed by `docker port`
    * `:engine_ps`       - lines printed by `ps -a --filter ... service=engine`
                           (the sidecar-detection query of `stop`)
    * `:release_running` - `true` makes `compose ... ps -q release` print a container id
                           (a running release, for `remote` and `rpc`)

  Feature 049 (published images) adds, defaulting to "pull succeeds, labels 1000 1000":

    * `:pull`         - `{exit, stderr}` of `docker pull`
    * `:image_labels` - printed for the label query, `"<uid> <gid> <identity>"`
                        (default `"1000 1000 any"`; omit the third field for a pre-050 image)
    * `:engine_labels` - same, for the engine image only (default: `:image_labels`)

  Feature 053 (target image build) adds, defaulting to "no target image yet, build succeeds":

    * `:base_id`       - printed for `image inspect -f '{{.Id}}'` (default `sha256:basebase`)
    * `:base_config`   - `"<user>|<workdir>"` printed for the `Config.User` query
                         (default `autonomous|/app`)
    * `:target_images` - tags that exist (`image inspect autonomous-target-*` fails otherwise);
                         a successful `build` adds its `-t` tag
    * `:build`         - `{exit, output}` of `docker build` (default `{0, ""}`); the output is
                         printed as BuildKit plain text. The generated Dockerfile and step table
                         are kept at `<base>/docker_state/last_dockerfile` / `last_steps` and the
                         context file list is logged as `ctx <path>` lines
    * `:target_ls`     - lines printed by `image ls` filtered on the target-image label
    * `:target_meta`   - `%{ref => "<created>|<labels json>"}` printed for the
                         `{{.Created}}|{{json .Config.Labels}}` query (the "what changed" input)
    * `:image_rm_exit` - exit status of `image rm` (default 0)
    * `:containers_after_build` - lines the `ps -a` listing gains once `build` ran (a second
                         start of the same target that came up while this one was building)
    * `:in_use`        - image IDs or tags that a container uses (`ps -a -q --filter ancestor=`)

  Feature 060 (private registries) adds:

    * `:save`          - `{exit, bytes}` of `docker save <tag>` (the post-build layer scan); default
                         `{0, <an empty tar archive>}`, a stream that holds no token

  Feature 055 (capabilities in the target image) adds:

    * `:engine_build`  - `{exit, output}` of `docker build --target engine ...` (the
                         `autonomous-engine:local` build of `target_image.py engine`); default
                         `{0, ""}`. The call is logged as an `args=` line like any other. A
                         successful build removes `autonomous-engine:local` from `:missing_images`
                         (so a second `image inspect` finds it); a failed one leaves it missing.
                         The orchestrator's own Dockerfile is never copied into `last_dockerfile`.

  Feature 061 (init) adds a scripted `init-session` one-off container (the `compose ... run --rm
  --no-deps -T -e AUTONOMOUS_INIT_STATE=<dir> -e AUTONOMOUS_INIT_ATTEMPT=<n> <service> init-session`
  call is logged like any other `args=` line):

    * `:init` - `%{repo:, worktree:, fork_ref:, segment:, attempts: %{n => attempt}}`. On attempt 1
                the stub plays `Init.Prepare`: `git worktree add -b autonomous-init <worktree>
                <fork_ref>` in `repo` and writes `prepare.json` (set `prepare: false` to skip). Each
                `attempt` is `%{files: %{relpath => content}, exit: code, session: "ok" | "failed",
                cost: number | nil, cost_source: "actual" | "estimate", conversations: [path], remove: [relpath],
                sleep: seconds}`: it first writes `saw-snapshot-<n>` (whether the host's
                `attempt-<n>.gitdir.json` already existed) and `started-<n>` in the state dir and
                sleeps `sleep` seconds, then removes `remove` from, and writes the files into,
                the worktree named by `prepare.json`, writes `attempt-<n>.session.json`, and
                exits with `exit` (default 0; 86, 87, 88, 89, 90, 92 as the real container would;
                a refusal exit on attempt 1 creates no worktree and writes no `prepare.json`,
                like a real refusal). An attempt without an entry behaves like `%{}`.

  Feature 062 adds the third run, `-e AUTONOMOUS_INIT_ATTEMPT=publish` (same overlays as attempts 1
  and 2, no session). Its entry is `attempts: %{"publish" => %{exit: 0 | 91 | 130, record: map |
  nil, sleep: seconds}}`: the stub writes `started-publish`, sleeps, writes `record` as
  `publish.json` in the state dir when given (the callback the real container's publish step
  would have run), and exits with `exit` (default 0). It never writes a session record.
  """

  # Since feature 052 every `shell|console|release` start runs `python3`. Under mise that is
  # a shim whose rate-limit warnings leak into the wrapper's output and make exact output
  # comparisons flaky, so the stub bin dir carries the real interpreter.
  defp link_python3(bin) do
    with {out, 0} <- System.cmd("python3", ["-c", "import sys; print(sys.executable)"]),
         real = String.trim(out),
         true <- File.exists?(real) do
      File.ln_s(real, Path.join(bin, "python3"))
    end

    :ok
  end

  # The container side of `init` (feature 061), as a script the stub shell runs.
  @init_stub ~S"""
  import json, os, subprocess, sys, time

  cfg_path, state, attempt = sys.argv[1], sys.argv[2], sys.argv[3]
  cfg = json.load(open(cfg_path))
  attempts = cfg.get("attempts", {})
  a = attempts.get(attempt, {})

  def write(path, text):
      tmp = path + ".tmp"
      with open(tmp, "w") as f:
          f.write(text)
      os.chmod(tmp, 0o600)
      os.replace(tmp, path)

  worktree = cfg["worktree"]
  # What the host had done before this container started (the retry's snapshot), and a marker
  # a test can wait on before it signals the wrapper.
  write(os.path.join(state, f"saw-snapshot-{attempt}"),
        str(os.path.exists(os.path.join(state, f"attempt-{attempt}.gitdir.json"))))
  write(os.path.join(state, f"started-{attempt}"), "")
  if a.get("sleep"):
      time.sleep(a["sleep"])

  REFUSALS = (86, 87, 88, 90, 92)
  if attempt == "1" and cfg.get("prepare", True) and a.get("exit", 0) not in REFUSALS:
      # From the sha, like Init.Prepare: a branch made from a remote-tracking ref would record
      # an upstream in .git/config, which check 1 rightly reports as a git-directory change.
      fork_sha = subprocess.run(
          ["git", "-C", cfg["repo"], "rev-parse", cfg["fork_ref"]],
          capture_output=True, text=True, check=True,
      ).stdout.strip()
      subprocess.run(
          ["git", "-C", cfg["repo"], "worktree", "add", "-q", "-b", "autonomous-init", worktree,
           fork_sha],
          check=True,
      )
      fork = subprocess.run(
          ["git", "-C", worktree, "rev-parse", "HEAD"], capture_output=True, text=True, check=True
      ).stdout.strip()
      remote, _, base = cfg["fork_ref"].partition("/")
      write(
          os.path.join(state, "prepare.json"),
          json.dumps({
              "version": 1, "repo": cfg["repo"], "segment": cfg.get("segment", "t-1a2b"),
              "remote": remote, "base": base, "base_ref": cfg["fork_ref"], "fork": fork,
              "branch": "autonomous-init", "worktree": worktree,
          }),
      )

  code = a.get("exit", 0)
  if attempt == "publish":
      # Feature 062: no session; the container's publish step leaves publish.json behind.
      # `after_files` writes untracked files into the worktree (a removal then refuses).
      for rel, content in a.get("after_files", {}).items():
          write(os.path.join(worktree, rel), content)
      if a.get("record") is not None:
          write(os.path.join(state, "publish.json"), json.dumps(a["record"]))
      sys.exit(code)
  if code in (0, 89):
      for rel in a.get("remove", []):
          try:
              os.remove(os.path.join(worktree, rel))
          except FileNotFoundError:
              pass
      for rel, content in a.get("files", {}).items():
          path = os.path.join(worktree, rel)
          os.makedirs(os.path.dirname(path), exist_ok=True)
          write(path, content)
      status = a.get("session", "ok" if code == 0 else "failed")
      write(
          os.path.join(state, f"attempt-{attempt}.session.json"),
          json.dumps({
              "version": 1, "attempt": int(attempt), "status": status,
              "reason": None if status == "ok" else "session failed",
              "conversations": a.get("conversations") or [f"/conv/init/{os.path.basename(state)}/c{attempt}.jsonl"],
              "capture": ["captured"],
              "cost_usd": a.get("cost", 0.6),
              "cost_source": a.get("cost_source", "estimate"),
              "model": "opus",
          }),
      )
  sys.exit(code)
  """

  @doc "Installs the stub under `base`; returns `%{bin: dir, log: path}`."
  def install(base, opts \\ []) do
    bin = Path.join(base, "bin")
    state = Path.join(base, "docker_state")
    log = Path.join(base, "docker.log")
    File.mkdir_p!(bin)
    File.mkdir_p!(state)
    link_python3(bin)

    Enum.each(Keyword.get(opts, :volumes, []), &File.write!(Path.join(state, "vol-" <> &1), ""))

    for {name, labels} <- Keyword.get(opts, :labels, %{}) do
      File.write!(Path.join(state, "labels-" <> name), labels)
    end

    File.write!(
      Path.join(state, "containers"),
      Enum.join(Keyword.get(opts, :containers, []), "\n")
    )

    image_exit = if Keyword.get(opts, :image, true), do: 0, else: 1
    run_exit = Keyword.get(opts, :run_exit, 0)
    segment = Keyword.get(opts, :segment, "t-1a2b")
    File.write!(Path.join(state, "image_env"), Keyword.get(opts, :image_env, ""))
    File.write!(Path.join(state, "ls"), Enum.join(Keyword.get(opts, :ls, []), "\n"))
    File.write!(Path.join(state, "engine_ls"), Enum.join(Keyword.get(opts, :engine_ls, []), "\n"))
    volume_rm_exit = Keyword.get(opts, :volume_rm_exit, 0)

    File.write!(Path.join(state, "base_id"), Keyword.get(opts, :base_id, "sha256:basebase"))

    File.write!(
      Path.join(state, "base_config"),
      Keyword.get(opts, :base_config, "autonomous|/app")
    )

    File.write!(
      Path.join(state, "target_images"),
      Enum.map_join(Keyword.get(opts, :target_images, []), &(&1 <> "\n"))
    )

    {build_rc, build_out} = Keyword.get(opts, :build, {0, ""})
    File.write!(Path.join(state, "build_out"), build_out)
    File.write!(Path.join(state, "target_ls"), Enum.join(Keyword.get(opts, :target_ls, []), "\n"))
    File.write!(Path.join(state, "in_use"), Enum.join(Keyword.get(opts, :in_use, []), "\n"))
    image_rm_exit = Keyword.get(opts, :image_rm_exit, 0)

    File.write!(
      Path.join(state, "containers_after_build"),
      Enum.join(Keyword.get(opts, :containers_after_build, []), "\n")
    )

    for {ref, meta} <- Keyword.get(opts, :target_meta, %{}) do
      File.write!(Path.join(state, "meta-" <> ref), meta)
    end

    compose_version = Keyword.get(opts, :compose_version, "2.30.0")
    client_exit = Keyword.get(opts, :client, 0)
    {up_rc, up_out} = Keyword.get(opts, :engine_up, {0, ""})

    File.write!(
      Path.join(state, "missing_images"),
      Enum.join(Keyword.get(opts, :missing_images, []), "\n")
    )

    {engine_build_rc, engine_build_out} = Keyword.get(opts, :engine_build, {0, ""})
    File.write!(Path.join(state, "engine_build_out"), engine_build_out)

    {save_rc, save_bytes} = Keyword.get(opts, :save, {0, :binary.copy(<<0>>, 10_240)})
    File.write!(Path.join(state, "save_out"), save_bytes)

    {pull_rc, pull_err} = Keyword.get(opts, :pull, {0, ""})
    File.write!(Path.join(state, "pull_err"), pull_err)
    image_labels = Keyword.get(opts, :image_labels, "1000 1000 any")
    File.write!(Path.join(state, "image_labels"), image_labels)

    File.write!(
      Path.join(state, "engine_labels"),
      Keyword.get(opts, :engine_labels, image_labels)
    )

    File.write!(Path.join(state, "engine_up_out"), up_out)
    File.write!(Path.join(state, "engine_logs"), Keyword.get(opts, :engine_logs, ""))
    File.write!(Path.join(state, "agent_logs"), Keyword.get(opts, :agent_logs, ""))
    File.write!(Path.join(state, "engine_ps"), Enum.join(Keyword.get(opts, :engine_ps, []), "\n"))

    if Keyword.get(opts, :release_running, false),
      do: File.write!(Path.join(state, "release_running"), "")

    case Keyword.get(opts, :agent_exit) do
      nil -> :ok
      code -> File.write!(Path.join(state, "agent_exit"), to_string(code))
    end

    for {cid, mapping} <- Keyword.get(opts, :published, %{}) do
      File.write!(Path.join(state, "port-" <> cid), mapping)
    end

    init_cfg = Keyword.get(opts, :init)

    if init_cfg do
      File.write!(Path.join(state, "init.json"), Jason.encode!(init_cfg))
      File.write!(Path.join(state, "init_stub.py"), @init_stub)
    end

    stub = Path.join(bin, "docker")

    File.write!(stub, """
    #!/bin/sh
    if [ "$1 $2 $3" = "compose version --short" ]; then echo #{compose_version}; exit 0; fi
    echo "args=$*" >> "#{log}"
    echo "env WITH_DOCKER=[${WITH_DOCKER:-}] SEGMENT=[${AUTONOMOUS_INSTANCE_SEGMENT:-}]" >> "#{log}"
    echo "ids UID=[${AUTONOMOUS_UID:-}] GID=[${AUTONOMOUS_GID:-}]" >> "#{log}"
    echo "target IMAGE=[${AUTONOMOUS_TARGET_IMAGE:-}]" >> "#{log}"
    echo "declared DECLARED=[${AUTONOMOUS_DECLARED_ENV:-}]" >> "#{log}"
    echo "rundefaults RUN=[${AUTONOMOUS_RUN_DEFAULTS:-}]" >> "#{log}"
    state="#{state}"
    case "$1 $2" in
      "volume inspect")
        shift 2
        name=""
        for a in "$@"; do name="$a"; done
        [ -e "$state/vol-$name" ] || exit 1
        [ -e "$state/labels-$name" ] && cat "$state/labels-$name"
        exit 0 ;;
      "volume create") exit 0 ;;
      "volume rm") exit #{volume_rm_exit} ;;
      "image inspect")
        for a in "$@"; do last="$a"; done
        grep -qxF "$last" "$state/missing_images" && exit 1
        case "$last" in
          autonomous-target-*) grep -qxF "$last" "$state/target_images" || exit 1 ;;
        esac
        case "$*" in
          *"json .Config.Labels"*) cat "$state/meta-$last"; echo; exit 0 ;;
          *"{{.Id}}"*) cat "$state/base_id"; echo; exit 0 ;;
          *"Config.User"*) cat "$state/base_config"; echo; exit 0 ;;
        esac
        case "$*" in
          *"dev.autonomous.uid"*)
            case "$last" in
              *autonomous-engine*) cat "$state/engine_labels" ;;
              *) cat "$state/image_labels" ;;
            esac
            exit 0 ;;
          *"-f"*) cat "$state/image_env" ;;
        esac
        exit #{image_exit} ;;
      "image ls")
        case "$*" in
          *"kind=target-image"*) cat "$state/target_ls"; echo ;;
        esac
        exit 0 ;;
      "image rm") exit #{image_rm_exit} ;;
      "volume ls")
        case "$*" in
          *engine-storage*) cat "$state/engine_ls" ;;
          *) cat "$state/ls" ;;
        esac
        exit 0 ;;
    esac
    case "$*" in
      *"command -v docker"*) exit #{client_exit} ;;
    esac
    case "$1" in
      compose)
        case "$*" in
          *" run "*" init-session")
            attempt=$(echo "$*" | sed -n 's/.*AUTONOMOUS_INIT_ATTEMPT=\\([0-9a-z]*\\).*/\\1/p')
            dir=$(echo "$*" | sed -n 's/.*AUTONOMOUS_INIT_STATE=\\([^ ]*\\).*/\\1/p')
            python3 "$state/init_stub.py" "$state/init.json" "$dir" "$attempt"
            exit $? ;;
          *" up -d "*" engine")
            cat "$state/engine_up_out"; exit #{up_rc} ;;
          *" logs "*" engine") cat "$state/engine_logs"; exit 0 ;;
          *" logs "*) cat "$state/agent_logs"; exit 0 ;;
          *" ps -aq "*)
            [ -e "$state/agent_exit" ] && echo cid-agent
            exit 0 ;;
          *" ps -q release")
            [ -e "$state/release_running" ] && echo cid-release
            exit 0 ;;
          *" identity")
            echo "AUTONOMOUS_INSTANCE_SEGMENT=#{segment}"
            echo "AUTONOMOUS_NODE_NAME=autonomous_#{segment}"
            echo "AUTONOMOUS_WORKTREE_ROOT=/home/autonomous/.autonomous/worktrees/#{segment}"
            exit 0 ;;
        esac
        exit 0 ;;
      build)
        case "$*" in
          *"--target engine"*)
            # Feature 055: the engine image of `target_image.py engine`, context = the repo root.
            if [ #{engine_build_rc} -eq 0 ]; then
              grep -vxF "autonomous-engine:local" "$state/missing_images" > "$state/missing_images.tmp" || true
              mv "$state/missing_images.tmp" "$state/missing_images"
            fi
            cat "$state/engine_build_out"; exit #{engine_build_rc} ;;
        esac
        for a in "$@"; do ctx="$a"; done
        tag=""
        prev=""
        for a in "$@"; do [ "$prev" = "-t" ] && tag="$a"; prev="$a"; done
        cp "$ctx/Dockerfile" "$state/last_dockerfile"
        cp "$ctx/steps.json" "$state/last_steps" 2>/dev/null || true
        (cd "$ctx" && find . -type f | sort | sed 's|^\./|ctx |') >> "#{log}"
        [ #{build_rc} -ne 0 ] || echo "$tag" >> "$state/target_images"
        [ ! -s "$state/containers_after_build" ] || cp "$state/containers_after_build" "$state/containers"
        cat "$state/build_out"; exit #{build_rc} ;;
      ps)
        case "$*" in
          *"ancestor="*)
            for a in "$@"; do case "$a" in ancestor=*) anc="${a#ancestor=}" ;; esac; done
            grep -qxF "$anc" "$state/in_use" && echo cid-in-use
            exit 0 ;;
          *"service=engine"*) cat "$state/engine_ps"; exit 0 ;;
        esac
        cat "$state/containers"; exit 0 ;;
      inspect)
        [ -e "$state/agent_exit" ] && echo "exited $(cat "$state/agent_exit")"
        exit 0 ;;
      port)
        [ -e "$state/port-$2" ] || exit 1
        cat "$state/port-$2"; exit 0 ;;
      pull)
        [ #{pull_rc} -eq 0 ] || cat "$state/pull_err" >&2
        exit #{pull_rc} ;;
      save) cat "$state/save_out"; exit #{save_rc} ;;
      run) exit #{run_exit} ;;
    esac
    exit 0
    """)

    File.chmod!(stub, 0o755)
    %{bin: bin, log: log}
  end

  # The console/release start repeats the live check after the target image step (FR-025).
  defp drop_second_live_check(argvs) do
    {kept, _} =
      Enum.reduce(argvs, {[], 0}, fn argv, {acc, seen} ->
        if String.starts_with?(argv, "ps --filter label=com.docker.compose.project=") do
          if seen == 1, do: {acc, 2}, else: {[argv | acc], seen + 1}
        else
          {[argv | acc], seen}
        end
      end)

    Enum.reverse(kept)
  end

  @doc """
  A loopback port free right now, for a wrapper run's `--port`. The wrapper's `port_busy`
  probe binds the port for a moment, so async tests sharing one fixed port saw each other's
  probe and the wrapper refused with 76 ("console port is already in use") at random.
  """
  def free_port do
    {:ok, l} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(l)
    :gen_tcp.close(l)
    Integer.to_string(port)
  end

  @doc "Recorded docker calls, or `\"\"` when none (includes the `env ...` lines of feature 046)."
  def calls(%{log: log}), do: if(File.exists?(log), do: File.read!(log), else: "")

  @doc "Just the argv of each recorded call, oldest first (the `args=` lines, prefix removed)."
  def argvs(ctx) do
    for "args=" <> argv <- String.split(calls(ctx), "\n"), do: argv
  end

  @doc """
  `argvs/1` with the feature-053 start step taken out: the two base `image inspect` queries,
  the `build`, and the `-f compose.target-image.yaml` overlay. Wrapper tests of the older
  features (046, 049, 041) use it so their exact call sequences keep asserting their own
  contracts; the 053 tests use `argvs/1`.
  """
  def argvs_without_target_image(ctx) do
    ctx
    |> argvs()
    |> Enum.reject(fn argv ->
      String.starts_with?(argv, "build ") or
        String.starts_with?(argv, "image inspect -f {{.Id}} ") or
        String.starts_with?(argv, "image inspect -f {{.Config.User}}|") or
        String.starts_with?(argv, "image inspect autonomous-target-") or
        String.starts_with?(argv, "image ls --filter label=dev.autonomous.kind=target-image")
    end)
    |> drop_second_live_check()
    |> Enum.map(&String.replace(&1, " -f compose.target-image.yaml", ""))
  end
end
