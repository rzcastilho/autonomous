defmodule Autonomous.HarnessDescription do
  @moduledoc """
  One harness, as data (feature 066, `contracts/harness-description.md`): everything the
  orchestrator knows about a coding-agent CLI that is not generic — its provider, the
  directory of its Spec Kit integration, how a skill is invoked, which models it accepts,
  how approval works, which credentials it needs and which wording-dependent checks apply.

  Pure: `decode/3` validates a decoded JSON map strictly and returns a struct or **every**
  violation; nothing here reads a file, the environment or the harness library. The provider is
  checked against names the caller passes (`:provider_names`), so only `Autonomous.Harness`
  ever names the harness library. `scripts/target_file.py` applies the same rules to the same
  files (`harness_catalog_parity_test`).

  No function branches on `name`; consumers read a field.
  """

  @enforce_keys [:name, :label, :provider, :invocation]
  defstruct [
    :name,
    :label,
    :provider,
    :invocation,
    :skill_dir,
    integration: %{dir: nil, install: nil},
    models: %{
      accepted: [],
      pattern: nil,
      regex: nil,
      defaults: %{},
      resolvable: [],
      resolve_env: nil
    },
    approval: :permission_responder,
    headless_disallowed: [],
    credentials: %{env: [], login_files: []},
    tools: %{meta_key: nil, native: %{}},
    prompt_terms: %{},
    checks: []
  ]

  @type t :: %__MODULE__{
          name: String.t(),
          label: String.t(),
          provider: String.t(),
          invocation: String.t(),
          skill_dir: String.t(),
          integration: %{dir: String.t(), install: String.t()},
          models: %{
            accepted: [String.t()],
            pattern: String.t() | nil,
            regex: Regex.t() | nil,
            defaults: %{atom() => String.t()},
            resolvable: [String.t()],
            resolve_env: String.t() | nil
          },
          approval: :permission_responder,
          headless_disallowed: [String.t()],
          credentials: %{env: [String.t()], login_files: [String.t()]},
          tools: %{meta_key: String.t() | nil, native: %{String.t() => String.t()}},
          prompt_terms: %{String.t() => String.t()},
          checks: [atom()]
        }

  @version 1
  @name_re ~r/\A[a-z][a-z0-9_]*\z/
  @top_keys ~w(version name label provider integration invocation skill_dir models approval
               headless_disallowed credentials tools prompt_terms checks)
  @default_keys ~w(specify clarify plan tasks analyze implement converge describe
                   auto_remediation init assess review fix test)
  @default_atoms %{
    "specify" => :specify,
    "clarify" => :clarify,
    "plan" => :plan,
    "tasks" => :tasks,
    "analyze" => :analyze,
    "implement" => :implement,
    "converge" => :converge,
    "describe" => :describe,
    "auto_remediation" => :auto_remediation,
    "init" => :init,
    "assess" => :assess,
    "review" => :review,
    "fix" => :fix,
    "test" => :test
  }
  @approvals %{"permission_responder" => :permission_responder}
  @checks %{
    "workspace_trust" => :workspace_trust,
    "session_exit_stderr" => :session_exit_stderr,
    "stranded_background" => :stranded_background
  }

  @doc "The keys a `models.defaults` map must carry (and no others)."
  @spec default_keys() :: [String.t()]
  def default_keys, do: @default_keys

  @doc """
  Decode `map` (a parsed description file). `file` names the file in every violation.

  Options: `:provider_names` — the provider names that exist (`[String.t()]`), or `:any`
  (default) to skip that check.
  """
  @spec decode(map(), String.t(), keyword()) :: {:ok, t()} | {:error, [String.t()]}
  def decode(map, file, opts \\ [])

  def decode(map, file, opts) when is_map(map) do
    provider_names = Keyword.get(opts, :provider_names, :any)
    stem = file |> Path.basename() |> Path.rootname()
    v = []

    v = v ++ unknown_keys(map, @top_keys, "", file)
    v = v ++ check_version(map, file)
    {name, v} = take_name(map, stem, file, v)
    {label, v} = take_string(map, "label", file, v)
    {provider, v} = take_provider(map, provider_names, file, v)
    {invocation, v} = take_invocation(map, file, v)
    {skill_dir, v} = take_skill_dir(map, file, v)
    {integration, v} = take_integration(map, file, v)
    {models, v} = take_models(map, file, v)
    {approval, v} = take_approval(map, file, v)
    {disallowed, v} = take_string_list(map, "headless_disallowed", file, v)
    {credentials, v} = take_credentials(map, file, v)
    {tools, v} = take_tools(map, file, v)
    {terms, v} = take_prompt_terms(map, file, v)
    {checks, v} = take_checks(map, file, v)

    if v == [] do
      {:ok,
       %__MODULE__{
         name: name,
         label: label,
         provider: provider,
         invocation: invocation,
         skill_dir: skill_dir,
         integration: integration,
         models: models,
         approval: approval,
         headless_disallowed: disallowed,
         credentials: credentials,
         tools: tools,
         prompt_terms: terms,
         checks: checks
       }}
    else
      {:error, v}
    end
  end

  def decode(_other, file, _opts), do: {:error, ["#{file}: must be a JSON object"]}

  @doc "True when `model` is one of the accepted names or matches the pattern (whole string)."
  @spec accepts_model?(t(), term()) :: boolean()
  def accepts_model?(%__MODULE__{models: m}, model) when is_binary(model) do
    model in m.accepted or (m.regex != nil and Regex.match?(m.regex, model))
  end

  def accepts_model?(_description, _model), do: false

  @doc """
  The model rule as operator text: `one of a, b`, `matching <pattern>`, or both joined with
  ` or `. Reason texts of both validators use it.
  """
  @spec model_rule(t()) :: String.t()
  def model_rule(%__MODULE__{models: m}) do
    parts =
      if(m.accepted == [], do: [], else: ["one of " <> Enum.join(m.accepted, ", ")]) ++
        if(m.pattern, do: ["matching " <> m.pattern], else: [])

    Enum.join(parts, " or ")
  end

  @doc "Substitute `{command}` in the invocation template."
  @spec invocation(t(), String.t() | atom()) :: String.t()
  def invocation(%__MODULE__{invocation: template}, command),
    do: String.replace(template, "{command}", to_string(command))

  @doc """
  The folder, under the integration directory, that holds `command`'s skill
  (feature 070: the bugfix preflight looks for it).
  """
  @spec skill_dir(t(), String.t() | atom()) :: String.t()
  def skill_dir(%__MODULE__{skill_dir: template}, command),
    do: String.replace(template, "{command}", to_string(command))

  @doc "`true` when `check` (e.g. `:workspace_trust`) applies to this harness."
  @spec check?(t(), atom()) :: boolean()
  def check?(%__MODULE__{checks: checks}, check), do: check in checks

  # ---- pieces ---------------------------------------------------------------

  defp check_version(%{"version" => @version}, _file), do: []

  defp check_version(%{"version" => other}, file),
    do: ["#{file}: version: unsupported version #{inspect(other)} (expected #{@version})"]

  defp check_version(_map, file), do: ["#{file}: version: is required"]

  defp take_name(map, stem, file, v) do
    case Map.get(map, "name") do
      name when is_binary(name) ->
        cond do
          not Regex.match?(@name_re, name) ->
            {name, v ++ ["#{file}: name: must match [a-z][a-z0-9_]*"]}

          name == "default" ->
            {name, v ++ ["#{file}: name: \"default\" is reserved as a route key"]}

          name != stem ->
            {name, v ++ ["#{file}: name: must equal the file stem (#{stem})"]}

          true ->
            {name, v}
        end

      nil ->
        {nil, v ++ ["#{file}: name: is required"]}

      _ ->
        {nil, v ++ ["#{file}: name: must be a string"]}
    end
  end

  defp take_string(map, key, file, v, path \\ nil) do
    path = path || key

    case Map.get(map, key) do
      s when is_binary(s) and s != "" -> {s, v}
      nil -> {nil, v ++ ["#{file}: #{path}: is required"]}
      _ -> {nil, v ++ ["#{file}: #{path}: must be a non-empty string"]}
    end
  end

  defp take_provider(map, provider_names, file, v) do
    {provider, v} = take_string(map, "provider", file, v)

    v =
      if is_binary(provider) and is_list(provider_names) and provider not in provider_names,
        do: v ++ ["#{file}: provider: #{inspect(provider)} is not a known provider"],
        else: v

    {provider, v}
  end

  defp take_invocation(map, file, v) do
    {template, v} = take_string(map, "invocation", file, v)

    v =
      if is_binary(template) and length(String.split(template, "{command}")) != 2,
        do: v ++ ["#{file}: invocation: must contain {command} exactly once"],
        else: v

    {template, v}
  end

  defp take_skill_dir(map, file, v) do
    {template, v} = take_string(map, "skill_dir", file, v)

    v =
      cond do
        not is_binary(template) ->
          v

        length(String.split(template, "{command}")) != 2 ->
          v ++ ["#{file}: skill_dir: must contain {command} exactly once"]

        Path.type(template) != :relative or ".." in Path.split(template) ->
          v ++ ["#{file}: skill_dir: must be a relative path inside the integration dir"]

        true ->
          v
      end

    {template, v}
  end

  defp take_integration(map, file, v) do
    case Map.get(map, "integration") do
      %{} = t ->
        v = v ++ unknown_keys(t, ~w(dir install), "integration.", file)
        {dir, v} = take_string(t, "dir", file, v, "integration.dir")
        {install, v} = take_string(t, "install", file, v, "integration.install")

        v =
          if is_binary(dir) and (Path.type(dir) == :absolute or ".." in Path.split(dir)),
            do: v ++ ["#{file}: integration.dir: must be a relative path inside the target"],
            else: v

        {%{dir: dir, install: install}, v}

      nil ->
        {%{dir: nil, install: nil}, v ++ ["#{file}: integration: is required"]}

      _ ->
        {%{dir: nil, install: nil}, v ++ ["#{file}: integration: must be an object"]}
    end
  end

  defp take_models(map, file, v) do
    empty = %{
      accepted: [],
      pattern: nil,
      regex: nil,
      defaults: %{},
      resolvable: [],
      resolve_env: nil
    }

    case Map.get(map, "models") do
      %{} = t ->
        v =
          v ++
            unknown_keys(t, ~w(accepted pattern defaults resolvable resolve_env), "models.", file)

        {accepted, v} = take_string_list(t, "accepted", file, v, "models.accepted")
        {pattern, regex, v} = take_pattern(t, file, v)
        {resolvable, v} = take_string_list(t, "resolvable", file, v, "models.resolvable")
        {resolve_env, v} = take_resolve_env(t, file, v)

        v =
          if accepted == [] and pattern == nil,
            do: v ++ ["#{file}: models: needs a non-empty accepted list or a pattern"],
            else: v

        partial = %{empty | accepted: accepted, pattern: pattern, regex: regex}
        {defaults, v} = take_defaults(t, partial, file, v)

        {%{partial | defaults: defaults, resolvable: resolvable, resolve_env: resolve_env}, v}

      nil ->
        {empty, v ++ ["#{file}: models: is required"]}

      _ ->
        {empty, v ++ ["#{file}: models: must be an object"]}
    end
  end

  defp take_pattern(t, file, v) do
    case Map.fetch(t, "pattern") do
      {:ok, nil} ->
        {nil, nil, v}

      {:ok, p} when is_binary(p) and p != "" ->
        case compile_pattern(p) do
          {:ok, regex} -> {p, regex, v}
          {:error, why} -> {p, nil, v ++ ["#{file}: models.pattern: #{why}"]}
        end

      {:ok, _} ->
        {nil, nil, v ++ ["#{file}: models.pattern: must be a non-empty string or null"]}

      :error ->
        {nil, nil, v ++ ["#{file}: models.pattern: is required (use null for none)"]}
    end
  end

  @doc """
  Compile a model pattern, matched against the whole string. Only the subset both engines
  share is allowed: classes, quantifiers, alternation, grouping; no look-around, no
  backreferences, no named groups, escapes only `\\d \\w \\s` (and upper-case) or a
  punctuation character.
  """
  @spec compile_pattern(String.t()) :: {:ok, Regex.t()} | {:error, String.t()}
  def compile_pattern(p) do
    cond do
      Regex.match?(~r/\(\?(?!:)/, p) ->
        {:error,
         "only the regex subset shared with the host validator is allowed (no look-around, named groups or flags)"}

      String.contains?(Regex.replace(~r/\\(?:[dDwWsS]|[^A-Za-z0-9])/, p, ""), "\\") ->
        {:error,
         "only the regex subset shared with the host validator is allowed (unsupported escape)"}

      true ->
        case Regex.compile("\\A(?:" <> p <> ")\\z") do
          {:ok, regex} -> {:ok, regex}
          {:error, {msg, _}} -> {:error, "is not a valid regex: #{msg}"}
        end
    end
  end

  defp take_resolve_env(t, file, v) do
    case Map.fetch(t, "resolve_env") do
      {:ok, nil} ->
        {nil, v}

      {:ok, s} when is_binary(s) ->
        if String.contains?(s, "{ALIAS}"),
          do: {s, v},
          else: {s, v ++ ["#{file}: models.resolve_env: must contain {ALIAS}"]}

      {:ok, _} ->
        {nil, v ++ ["#{file}: models.resolve_env: must be a string or null"]}

      :error ->
        {nil, v ++ ["#{file}: models.resolve_env: is required (use null for none)"]}
    end
  end

  defp take_defaults(t, partial, file, v) do
    case Map.get(t, "defaults") do
      %{} = d ->
        extra = Map.keys(d) -- @default_keys
        missing = @default_keys -- Map.keys(d)

        v =
          v ++
            Enum.map(Enum.sort(extra), &"#{file}: models.defaults.#{&1}: unknown key") ++
            Enum.map(missing, &"#{file}: models.defaults.#{&1}: is required")

        probe = %__MODULE__{
          name: "x",
          label: "x",
          provider: "x",
          invocation: "x",
          models: partial
        }

        {out, v} =
          Enum.reduce(@default_keys, {%{}, v}, fn key, {acc, v} ->
            case Map.fetch(d, key) do
              {:ok, m} when is_binary(m) ->
                if accepts_model?(probe, m),
                  do: {Map.put(acc, Map.fetch!(@default_atoms, key), m), v},
                  else:
                    {acc,
                     v ++
                       [
                         "#{file}: models.defaults.#{key}: #{inspect(m)} is not accepted by its own harness (#{model_rule(probe)})"
                       ]}

              {:ok, _} ->
                {acc, v ++ ["#{file}: models.defaults.#{key}: must be a string"]}

              :error ->
                {acc, v}
            end
          end)

        {out, v}

      nil ->
        {%{}, v ++ ["#{file}: models.defaults: is required"]}

      _ ->
        {%{}, v ++ ["#{file}: models.defaults: must be an object"]}
    end
  end

  defp take_approval(map, file, v) do
    case Map.get(map, "approval") do
      a when is_binary(a) ->
        case Map.fetch(@approvals, a) do
          {:ok, atom} ->
            {atom, v}

          :error ->
            {:permission_responder,
             v ++ ["#{file}: approval: #{inspect(a)} is not one of permission_responder"]}
        end

      nil ->
        {:permission_responder, v ++ ["#{file}: approval: is required"]}

      _ ->
        {:permission_responder, v ++ ["#{file}: approval: must be a string"]}
    end
  end

  defp take_credentials(map, file, v) do
    empty = %{env: [], login_files: []}

    case Map.get(map, "credentials") do
      %{} = t ->
        v = v ++ unknown_keys(t, ~w(env login_files), "credentials.", file)
        {env, v} = take_string_list(t, "env", file, v, "credentials.env")
        {files, v} = take_string_list(t, "login_files", file, v, "credentials.login_files")

        v =
          v ++
            for f <- files, Path.type(f) == :absolute or ".." in Path.split(f) do
              "#{file}: credentials.login_files: #{inspect(f)} must be relative to $HOME"
            end

        {%{env: env, login_files: files}, v}

      nil ->
        {empty, v ++ ["#{file}: credentials: is required"]}

      _ ->
        {empty, v ++ ["#{file}: credentials: must be an object"]}
    end
  end

  defp take_tools(map, file, v) do
    empty = %{meta_key: nil, native: %{}}

    case Map.get(map, "tools") do
      %{} = t ->
        v = v ++ unknown_keys(t, ~w(meta_key native), "tools.", file)

        {meta, v} =
          case Map.fetch(t, "meta_key") do
            {:ok, nil} ->
              {nil, v}

            {:ok, s} when is_binary(s) and s != "" ->
              {s, v}

            {:ok, _} ->
              {nil, v ++ ["#{file}: tools.meta_key: must be a non-empty string or null"]}

            :error ->
              {nil, v ++ ["#{file}: tools.meta_key: is required (use null for none)"]}
          end

        {native, v} = take_string_map(t, "native", file, v, "tools.native")
        {%{meta_key: meta, native: native}, v}

      nil ->
        {empty, v ++ ["#{file}: tools: is required"]}

      _ ->
        {empty, v ++ ["#{file}: tools: must be an object"]}
    end
  end

  defp take_prompt_terms(map, file, v),
    do: take_string_map(map, "prompt_terms", file, v, "prompt_terms")

  defp take_checks(map, file, v) do
    {names, v} = take_string_list(map, "checks", file, v)

    Enum.reduce(names, {[], v}, fn name, {acc, v} ->
      case Map.fetch(@checks, name) do
        {:ok, atom} ->
          {acc ++ [atom], v}

        :error ->
          {acc,
           v ++
             [
               "#{file}: checks: #{inspect(name)} is not one of #{Enum.join(Map.keys(@checks) |> Enum.sort(), ", ")}"
             ]}
      end
    end)
  end

  defp take_string_list(map, key, file, v, path \\ nil) do
    path = path || key

    case Map.get(map, key) do
      l when is_list(l) ->
        if Enum.all?(l, &(is_binary(&1) and &1 != "")),
          do: {l, v},
          else: {[], v ++ ["#{file}: #{path}: must be a list of non-empty strings"]}

      nil ->
        {[], v ++ ["#{file}: #{path}: is required"]}

      _ ->
        {[], v ++ ["#{file}: #{path}: must be a list"]}
    end
  end

  defp take_string_map(map, key, file, v, path) do
    case Map.get(map, key) do
      %{} = m ->
        if Enum.all?(m, fn {k, val} -> is_binary(k) and is_binary(val) end),
          do: {m, v},
          else: {%{}, v ++ ["#{file}: #{path}: must map strings to strings"]}

      nil ->
        {%{}, v ++ ["#{file}: #{path}: is required"]}

      _ ->
        {%{}, v ++ ["#{file}: #{path}: must be an object"]}
    end
  end

  defp unknown_keys(map, allowed, prefix, file) do
    for key <- Enum.sort(Map.keys(map)), key not in allowed do
      "#{file}: #{prefix}#{key}: unknown field"
    end
  end
end
