#!/usr/bin/env python3
"""Target file validation (feature 052): `.autonomous.toml` in the target checkout.

Host-side only, stdlib only. Called by scripts/autonomous before any image,
container, network or volume exists. Contracts:
specs/052-target-file-start-refusal/contracts/.

  target_file.py check   --repo <absolute target path> [--print-capabilities]
  target_file.py run-defaults --repo <absolute target path>
  target_file.py registries --repo <absolute target path> [--write-overlay <path>]
  target_file.py harness-check --harness <name> [--model <model>]
  target_file.py volumes plan|show|select --repo <absolute target path> ...

Reads <repo>/.autonomous.toml. `check` writes nothing to disk and prints only to stderr,
except `--print-capabilities` (feature 055), which prints one stdout line on exit 0:
`web=<v|0> desktop=<0|1> android=<0|1> docker=<0|1>`.
`run-defaults` (feature 059) prints the validated `[run]` table as one JSON v1 line (nothing when
there is no `[run]` or it is empty). `volumes` (feature 058) reads only the `[[volume]]` table; `plan --write-overlay` is the one
write. Exit 0 valid, 2 any violation (or Python older than 3.11).
"""
import json
import argparse
import importlib.util
import os
import posixpath
import re
import subprocess
import sys

EXIT_OK = 0
EXIT_USAGE = 2
EXIT_REGISTRY_TOKEN = 85

TARGET_FILE = ".autonomous.toml"


def load_volumes():
    """Load the sibling scripts/volumes.py by path (works under `python3 -I`)."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "volumes.py")
    spec = importlib.util.spec_from_file_location("volumes", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


volumes = load_volumes()


def load_capabilities():
    """Load the sibling scripts/capabilities.py by path (works under `python3 -I`)."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "capabilities.py")
    spec = importlib.util.spec_from_file_location("capabilities", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


capabilities = load_capabilities()


class Violations:
    """Ordered collector. Identity is (key, reason); repeats are dropped."""

    def __init__(self):
        self.items = []
        self._seen = set()

    def add(self, key, reason):
        """`key` is a dotted path with 1-based indexes, or None for a keyless line."""
        ident = (key, reason)
        if ident in self._seen:
            return
        self._seen.add(ident)
        self.items.append(ident)

    def __bool__(self):
        return bool(self.items)

    def __len__(self):
        return len(self.items)


def render_violations(path, violations):
    """The violation block of contracts/target-file-format.md."""
    n = len(violations)
    lines = [f"autonomous: {path}: {n} problem{'' if n == 1 else 's'}"]
    for key, reason in violations.items:
        lines.append(f"autonomous:   {key}: {reason}" if key else f"autonomous:   {reason}")
    lines.append("autonomous: nothing was started; fix .autonomous.toml and retry")
    return "\n".join(lines)


def read_text(path, violations):
    """File text, or None after recording one keyless line naming the cause."""
    if os.path.islink(path) and not os.path.exists(path):
        violations.add(None, "does not resolve")
        return None
    repo = os.path.dirname(path)
    if os.path.islink(path) and not volumes.inside(os.path.realpath(path), os.path.realpath(repo)):
        violations.add(None, "is a symlink resolving outside the repository")
        return None
    if os.path.isdir(path):
        violations.add(None, "is a directory, not a file")
        return None
    try:
        with open(path, "rb") as f:
            raw = f.read()
    except OSError as e:
        violations.add(None, f"cannot be read: {e.strerror or e}")
        return None
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        violations.add(None, "is not valid UTF-8")
        return None


def parse(path, violations):
    """The parsed document, or None after a parse-level violation (stops all checks)."""
    import tomllib

    text = read_text(path, violations)
    if text is None:
        return None
    if not text.strip():
        violations.add(None, "file is empty")
        return None
    try:
        return tomllib.loads(text)
    except tomllib.TOMLDecodeError as e:
        violations.add(None, f"not valid TOML: {e}")
        return None


# Same grammar as `add_apt` in scripts/autonomous (guarded by target_file_apt_grammar_test).
APT_RE = re.compile(r"^[a-z0-9][a-z0-9+.-]+(:[a-z0-9-]+)?(=[A-Za-z0-9.+~:-]+)?$")
TOP_KEYS = ("version", "image", "volume", "run", "registry")
IMAGE_KEYS = ("apt", "setup", "manager", "capabilities")
MANAGER_KEYS = ("name", "install", "run", "files", "path", "env")


def check(repo, print_capabilities=False):
    path = os.path.join(repo, TARGET_FILE)
    violations = Violations()
    doc = parse(path, violations)
    manager_files = []
    cap_decl = None
    if doc is not None:
        manager_files, cap_decl = validate(doc, repo, violations)
    if violations:
        print(render_violations(path, violations), file=sys.stderr)
        return EXIT_USAGE
    for rel in drift(repo, [TARGET_FILE] + manager_files):
        print(
            f"autonomous: warning: {rel} differs from its committed version; using the working tree",
            file=sys.stderr,
        )
    if print_capabilities:
        print(capabilities.print_line(cap_decl))
    return EXIT_OK


def unknown(key, value):
    is_table = isinstance(value, dict) or (
        isinstance(value, list) and value and all(isinstance(v, dict) for v in value)
    )
    return "unknown table" if is_table else "unknown key"


def string_list(value, key, violations, what="a list of strings"):
    """The entries when `value` is a list of strings, else None after a violation."""
    if not isinstance(value, list) or not all(isinstance(v, str) for v in value):
        violations.add(key, f"must be {what}")
        return None
    return value


def commands(value, key, violations):
    items = string_list(value, key, violations)
    if items is None:
        return
    for n, cmd in enumerate(items, 1):
        if not cmd.strip():
            violations.add(f"{key}[{n}]", "command is empty")
        elif "\n" in cmd or "\r" in cmd:
            violations.add(f"{key}[{n}]", "command must be a single line")


def validate(doc, repo, violations):
    """Schema rules (version 1). Appends every violation.

    Returns `(manager files, [image.capabilities] table or None)`.
    """
    version = doc.get("version")
    if "version" not in doc:
        violations.add("version", "is required")
    elif isinstance(version, bool) or not isinstance(version, int) or version != 1:
        violations.add("version", "must be the integer 1")
    for key, value in doc.items():
        if key not in TOP_KEYS:
            violations.add(key, unknown(key, value))
    files = []
    decl = None
    if "image" in doc:
        image = doc["image"]
        if not isinstance(image, dict):
            violations.add("image", "must be a table")
        else:
            files, decl = validate_image(image, repo, violations)
    if "volume" in doc:
        entries = volume_entries(doc["volume"], violations)
        if entries:
            setters, manager_paths = manager_context(doc)
            ctx = {
                "repo": repo,
                "capability_vars": capabilities.variables_in_use(decl),
                "setters": setters,
                "manager_paths": manager_paths,
            }
            for key, reason in volumes.validate(entries, ctx):
                violations.add(key, reason)
    if "run" in doc:
        validate_run(doc["run"], violations)
    if "registry" in doc:
        validate_registries(doc["registry"], violations)
    return files, decl


# Feature 060: the `[[registry]]` table. The token is never declared: its host variable is derived
# from the name (`registry_variable`, mirrored by Autonomous.RegistryTokens.variable/1).
REGISTRY_KEYS = ("name", "ecosystem", "url", "scope")
REGISTRY_TOKEN_PREFIX = "AUTONOMOUS_REGISTRY_TOKEN_"
REGISTRY_TOKEN_MIN = 8


def registry_variable(name):
    """Host variable holding the token of registry `name`."""
    return REGISTRY_TOKEN_PREFIX + name.upper().replace("-", "_")


def validate_registries(value, violations):
    if not isinstance(value, list) or not all(isinstance(v, dict) for v in value):
        violations.add("registry", "must be an array of tables")
        return
    seen = set()
    for n, entry in enumerate(value, 1):
        base = f"registry[{n}]"
        for key, val in entry.items():
            if key not in REGISTRY_KEYS:
                violations.add(f"{base}.{key}", unknown(key, val))
        slug = "must be a lowercase slug of at most 63 characters"
        for key in ("name", "ecosystem"):
            val = entry.get(key)
            if key not in entry:
                violations.add(f"{base}.{key}", "is required")
            elif not isinstance(val, str):
                violations.add(f"{base}.{key}", "must be a string")
            elif len(val) > volumes.NAME_MAX or not volumes.NAME_RE.fullmatch(val):
                violations.add(f"{base}.{key}", slug)
            elif key == "name":
                if val in seen:
                    violations.add(f"{base}.name", f"{val} is declared more than once")
                seen.add(val)
        if "url" not in entry:
            violations.add(f"{base}.url", "is required")
        elif not isinstance(entry["url"], str):
            violations.add(f"{base}.url", "must be a string")
        else:
            problem = url_problem(entry["url"])
            if problem:
                violations.add(f"{base}.url", problem)
        if "scope" in entry:
            scope = entry["scope"]
            if not isinstance(scope, str):
                violations.add(f"{base}.scope", "must be a string")
            elif not scope.strip():
                violations.add(f"{base}.scope", "must not be empty")
            elif "\n" in scope or "\r" in scope:
                violations.add(f"{base}.scope", "must be a single line")


def url_problem(url):
    """Reason `url` is not an acceptable registry URL, else None. Never echoes userinfo."""
    from urllib.parse import urlsplit

    try:
        parts = urlsplit(url)
        host = parts.hostname
        parts.port  # noqa: B018 - raises ValueError on a malformed port
    except ValueError:
        return "must be an absolute http or https URL with a host"
    if parts.scheme not in ("http", "https") or not host or any(c.isspace() for c in url):
        return "must be an absolute http or https URL with a host"
    if "@" in parts.netloc:
        return "must not carry credentials (user@ or user:pass@)"
    return None


# Feature 059: the `[run]` table. Mirrors the orchestrator's rules (Autonomous.RunDefaults,
# Severity.parse/1, Remediation.Settings, InteractiveClarify.Settings); held equal by
# test/autonomous/run_defaults_parity_test.exs.
RUN_KEYS = ("plan_stack", "models", "analyze", "clarify", "limits", "bugfix")
# 066: `[run.harness]` is accepted in the file but is not part of what `init` writes (the init
# agent infers nothing about harnesses; priv/prompts/init_schema.md lists RUN_KEYS only).
RUN_FILE_KEYS = RUN_KEYS + ("harness",)
RUN_PHASES = (
    "specify", "clarify", "plan", "tasks", "analyze", "implement", "converge", "describe",
    "assess", "review", "fix", "test",
)


SEVERITIES = ("low", "medium", "high", "critical", "blocker")
POLICIES = ("escalate", "proceed")
RUN_ANALYZE = (
    "auto_remediation",
    "auto_remediation_threshold",
    "auto_remediation_attempt_limit",
    "auto_remediation_model",
    "auto_remediation_exhaustion_policy",
)
RUN_CLARIFY = ("interactive", "answer_timeout_s", "max_rounds")
RUN_LIMITS = ("phase_timeout_min", "implement_chunk_timeout_per_task_min")
RUN_BUGFIX = ("max_attempts", "max_refixes", "accept_deferred")
# 065: refused by name; the chunk deadline is the bound.
RETIRED_RUN_LIMITS = {
    "implement_max_turns": "is retired (065): a chunk is bounded by its deadline "
    "(run.limits.implement_chunk_timeout_per_task_min)",
}


# Feature 066: harness descriptions (`priv/harnesses/<name>.json`, plus the directories named by
# AUTONOMOUS_HARNESS_DIRS, colon-separated; set by tests only). The same files the orchestrator's
# Autonomous.HarnessCatalog reads; held equal by test/autonomous/harness_catalog_parity_test.exs.
# The one place outside that module that spells a harness name: the built-in default.
DEFAULT_HARNESS = "claude"
HARNESS_VERSION = 1
HARNESS_NAME_RE = re.compile(r"[a-z][a-z0-9_]*")
HARNESS_TOP_KEYS = (
    "version", "name", "label", "provider", "integration", "invocation", "models", "approval",
    "headless_disallowed", "credentials", "tools", "prompt_terms", "checks", "skill_dir",
)
HARNESS_DEFAULT_KEYS = (
    "specify", "clarify", "plan", "tasks", "analyze", "implement", "converge", "describe",
    "auto_remediation", "init", "assess", "review", "fix", "test",
)
HARNESS_APPROVALS = ("permission_responder",)
HARNESS_CHECKS = ("workspace_trust", "session_exit_stderr", "stranded_background")
# Routable keys of `run.harness.<key>` (init is chosen by `scripts/autonomous init --harness`).
HARNESS_ROUTE_KEYS = (
    "specify", "clarify", "plan", "tasks", "analyze", "implement", "converge", "describe",
    "remediation", "auto_remediation", "assess", "review", "fix", "test",
)


def harness_dirs():
    here = os.path.dirname(os.path.abspath(__file__))
    dirs = [os.path.join(os.path.dirname(here), "priv", "harnesses")]
    extra = os.environ.get("AUTONOMOUS_HARNESS_DIRS", "")
    return dirs + [d for d in extra.split(":") if d]


def harness_pattern(pattern):
    """`(compiled, None)` for a model pattern in the subset both engines share, else `(None, why)`.
    Matched against the whole string."""
    if re.search(r"\(\?(?!:)", pattern):
        return None, (
            "only the regex subset shared with the orchestrator is allowed "
            "(no look-around, named groups or flags)"
        )
    if "\\" in re.sub(r"\\(?:[dDwWsS]|[^A-Za-z0-9])", "", pattern):
        return None, "only the regex subset shared with the orchestrator is allowed (unsupported escape)"
    try:
        return re.compile(pattern), None
    except re.error as exc:
        return None, f"is not a valid regex: {exc}"


def harness_string_list(value):
    return isinstance(value, list) and all(isinstance(v, str) and v != "" for v in value)


def harness_string_map(value):
    return isinstance(value, dict) and all(
        isinstance(k, str) and isinstance(v, str) for k, v in value.items()
    )


def harness_unknown(table, allowed, prefix, out):
    for key in sorted(table):
        if key not in allowed:
            out.append(f"{prefix}{key}: unknown field")


def decode_harness(doc, stem):
    """`(description dict, [])` or `(None, [violation, ...])` for one parsed description file."""
    if not isinstance(doc, dict):
        return None, ["must be a JSON object"]
    out = []
    harness_unknown(doc, HARNESS_TOP_KEYS, "", out)
    if "version" not in doc:
        out.append("version: is required")
    elif doc["version"] != HARNESS_VERSION or isinstance(doc["version"], bool):
        out.append(f"version: unsupported version {doc['version']!r} (expected {HARNESS_VERSION})")
    name = doc.get("name")
    if name is None:
        out.append("name: is required")
    elif not isinstance(name, str):
        out.append("name: must be a string")
    elif not HARNESS_NAME_RE.fullmatch(name):
        out.append("name: must match [a-z][a-z0-9_]*")
    elif name == "default":
        out.append('name: "default" is reserved as a route key')
    elif name != stem:
        out.append(f"name: must equal the file stem ({stem})")
    for key in ("label", "provider"):
        if key not in doc:
            out.append(f"{key}: is required")
        elif not isinstance(doc[key], str) or doc[key] == "":
            out.append(f"{key}: must be a non-empty string")
    inv = doc.get("invocation")
    if inv is None:
        out.append("invocation: is required")
    elif not isinstance(inv, str) or inv == "":
        out.append("invocation: must be a non-empty string")
    elif inv.count("{command}") != 1:
        out.append("invocation: must contain {command} exactly once")
    harness_skill_dir(doc, out)
    harness_integration(doc, out)
    models = harness_models(doc, out)
    approval = doc.get("approval")
    if approval is None:
        out.append("approval: is required")
    elif not isinstance(approval, str) or approval not in HARNESS_APPROVALS:
        out.append(f"approval: {approval!r} is not one of {', '.join(HARNESS_APPROVALS)}")
    if "headless_disallowed" not in doc:
        out.append("headless_disallowed: is required")
    elif not harness_string_list(doc["headless_disallowed"]):
        out.append("headless_disallowed: must be a list of non-empty strings")
    harness_credentials(doc, out)
    harness_tools(doc, out)
    if "prompt_terms" not in doc:
        out.append("prompt_terms: is required")
    elif not harness_string_map(doc["prompt_terms"]):
        out.append("prompt_terms: must map strings to strings")
    checks = doc.get("checks")
    if checks is None:
        out.append("checks: is required")
    elif not harness_string_list(checks):
        out.append("checks: must be a list of non-empty strings")
    else:
        for c in checks:
            if c not in HARNESS_CHECKS:
                out.append(f"checks: {c!r} is not one of {', '.join(sorted(HARNESS_CHECKS))}")
    if out:
        return None, out
    return {
        "name": doc["name"],
        "label": doc["label"],
        "models": models,
    }, []


def harness_skill_dir(doc, out):
    s = doc.get("skill_dir")
    if s is None:
        out.append("skill_dir: is required")
    elif not isinstance(s, str) or s == "":
        out.append("skill_dir: must be a non-empty string")
    elif s.count("{command}") != 1:
        out.append("skill_dir: must contain {command} exactly once")
    elif posixpath.isabs(s) or ".." in s.split("/"):
        out.append("skill_dir: must be a relative path inside the integration dir")


def harness_integration(doc, out):
    t = doc.get("integration")
    if t is None:
        out.append("integration: is required")
    elif not isinstance(t, dict):
        out.append("integration: must be an object")
    else:
        harness_unknown(t, ("dir", "install"), "integration.", out)
        for key in ("dir", "install"):
            if key not in t:
                out.append(f"integration.{key}: is required")
            elif not isinstance(t[key], str) or t[key] == "":
                out.append(f"integration.{key}: must be a non-empty string")
        d = t.get("dir")
        if isinstance(d, str) and d and (posixpath.isabs(d) or ".." in d.split("/")):
            out.append("integration.dir: must be a relative path inside the target")


def harness_models(doc, out):
    t = doc.get("models")
    if t is None:
        out.append("models: is required")
        return None
    if not isinstance(t, dict):
        out.append("models: must be an object")
        return None
    harness_unknown(t, ("accepted", "pattern", "defaults", "resolvable", "resolve_env"), "models.", out)
    accepted = t.get("accepted")
    if "accepted" not in t:
        out.append("models.accepted: is required")
        accepted = []
    elif not harness_string_list(accepted):
        out.append("models.accepted: must be a list of non-empty strings")
        accepted = []
    pattern, regex = None, None
    if "pattern" not in t:
        out.append("models.pattern: is required (use null for none)")
    elif t["pattern"] is not None:
        pattern = t["pattern"]
        if not isinstance(pattern, str) or pattern == "":
            out.append("models.pattern: must be a non-empty string or null")
            pattern = None
        else:
            regex, why = harness_pattern(pattern)
            if why:
                out.append(f"models.pattern: {why}")
    if "resolvable" not in t:
        out.append("models.resolvable: is required")
    elif not harness_string_list(t["resolvable"]):
        out.append("models.resolvable: must be a list of non-empty strings")
    if "resolve_env" not in t:
        out.append("models.resolve_env: is required (use null for none)")
    elif t["resolve_env"] is not None:
        env = t["resolve_env"]
        if not isinstance(env, str):
            out.append("models.resolve_env: must be a string or null")
        elif "{ALIAS}" not in env:
            out.append("models.resolve_env: must contain {ALIAS}")
    if not accepted and pattern is None:
        out.append("models: needs a non-empty accepted list or a pattern")
    models = {"accepted": accepted, "pattern": pattern, "regex": regex}
    defaults = t.get("defaults")
    if "defaults" not in t:
        out.append("models.defaults: is required")
    elif not isinstance(defaults, dict):
        out.append("models.defaults: must be an object")
    else:
        for key in sorted(set(defaults) - set(HARNESS_DEFAULT_KEYS)):
            out.append(f"models.defaults.{key}: unknown key")
        for key in HARNESS_DEFAULT_KEYS:
            if key not in defaults:
                out.append(f"models.defaults.{key}: is required")
            elif not isinstance(defaults[key], str):
                out.append(f"models.defaults.{key}: must be a string")
            elif not harness_accepts(models, defaults[key]):
                out.append(
                    f"models.defaults.{key}: {defaults[key]!r} is not accepted by its own "
                    f"harness ({harness_rule(models)})"
                )
    return models


def harness_credentials(doc, out):
    t = doc.get("credentials")
    if t is None:
        out.append("credentials: is required")
    elif not isinstance(t, dict):
        out.append("credentials: must be an object")
    else:
        harness_unknown(t, ("env", "login_files"), "credentials.", out)
        for key in ("env", "login_files"):
            if key not in t:
                out.append(f"credentials.{key}: is required")
            elif not harness_string_list(t[key]):
                out.append(f"credentials.{key}: must be a list of non-empty strings")
        if harness_string_list(t.get("login_files")):
            for f in t["login_files"]:
                if posixpath.isabs(f) or ".." in f.split("/"):
                    out.append(f"credentials.login_files: {f!r} must be relative to $HOME")


def harness_tools(doc, out):
    t = doc.get("tools")
    if t is None:
        out.append("tools: is required")
    elif not isinstance(t, dict):
        out.append("tools: must be an object")
    else:
        harness_unknown(t, ("meta_key", "native"), "tools.", out)
        if "meta_key" not in t:
            out.append("tools.meta_key: is required (use null for none)")
        elif t["meta_key"] is not None and (not isinstance(t["meta_key"], str) or t["meta_key"] == ""):
            out.append("tools.meta_key: must be a non-empty string or null")
        if "native" not in t:
            out.append("tools.native: is required")
        elif not harness_string_map(t["native"]):
            out.append("tools.native: must map strings to strings")


def harness_accepts(models, model):
    if not isinstance(model, str):
        return False
    if model in models["accepted"]:
        return True
    return models["regex"] is not None and models["regex"].fullmatch(model) is not None


def harness_rule(models):
    parts = []
    if models["accepted"]:
        parts.append("one of " + ", ".join(models["accepted"]))
    if models["pattern"]:
        parts.append("matching " + models["pattern"])
    return " or ".join(parts)


def load_harnesses():
    """`({name: description}, [violation line, ...])` over every description file."""
    found, problems = {}, []
    files = []
    for d in harness_dirs():
        try:
            names = sorted(n for n in os.listdir(d) if n.endswith(".json"))
        except OSError:
            continue
        files += [os.path.join(d, n) for n in names]
    paths = {}
    for path in files:
        stem = os.path.basename(path)[: -len(".json")]
        try:
            with open(path, encoding="utf-8") as fh:
                doc = json.load(fh)
        except (OSError, ValueError):
            problems.append(f"{path}: is not valid JSON")
            continue
        desc, out = decode_harness(doc, stem)
        if out:
            problems += [f"{path}: {line}" for line in out]
            continue
        if desc["name"] in found:
            problems.append(
                f"{desc['name']}: name: present in more than one file "
                f"({paths[desc['name']]}, {path})"
            )
            continue
        found[desc["name"]] = desc
        paths[desc["name"]] = path
    return found, problems


def cmd_harness_check(args):
    """Validate `--harness` / `--model` for `scripts/autonomous init` (contracts/init-harness-options.md)."""
    found, problems = load_harnesses()
    if not problems and DEFAULT_HARNESS not in found:
        problems.append(f"no description for the default harness {DEFAULT_HARNESS}")
    if problems:
        for line in problems:
            print(f"autonomous: {line}", file=sys.stderr)
        return EXIT_USAGE
    lines = []
    desc = found.get(args.harness)
    if desc is None:
        lines.append(f"--harness: is not one of {', '.join(sorted(found))}")
    elif args.model is not None and not harness_accepts(desc["models"], args.model):
        lines.append(f"--model: is not accepted by harness {desc['name']} ({harness_rule(desc['models'])})")
    for line in lines:
        print(f"autonomous: {line}", file=sys.stderr)
    return EXIT_USAGE if lines else EXIT_OK


def is_int(value):
    return isinstance(value, int) and not isinstance(value, bool)


def run_table(run, key, allowed, violations):
    """The sub-table `run[key]` (or None), after reporting unknown keys and a non-table value."""
    value = run[key]
    if not isinstance(value, dict):
        violations.add(f"run.{key}", "must be a table")
        return None
    for k, v in value.items():
        if allowed is not None and k not in allowed:
            violations.add(f"run.{key}.{k}", unknown(k, v))
    return value


def run_bool(table, key, path, violations):
    if key in table and not isinstance(table[key], bool):
        violations.add(path, "must be a boolean")


def run_range(table, key, path, low, high, violations):
    if key not in table:
        return
    value = table[key]
    if not is_int(value) or value < low or (high is not None and value > high):
        want = f"from {low} to {high}" if high is not None else f">= {low}"
        violations.add(path, f"must be an integer {want}")


def run_choice(table, key, path, choices, violations, fold=False):
    if key not in table:
        return
    value = table[key]
    probe = value.lower() if fold and isinstance(value, str) else value
    if not isinstance(value, str) or probe not in choices:
        violations.add(path, f"must be one of {', '.join(choices)}")


def routed_harness(run, key):
    """The harness name `key` routes to under `[run.harness]` (an invalid entry counts as unset:
    it is reported by `validate_run_harness`)."""
    table = run.get("harness")
    table = table if isinstance(table, dict) else {}
    found, _problems = load_harnesses()
    for k in (key, "default"):
        value = table.get(k)
        if isinstance(value, str) and value in found:
            return value
    return DEFAULT_HARNESS


def run_model(table, key, path, route_key, run, violations):
    """`run.models.<key>` / `run.analyze.auto_remediation_model`, validated against the harness
    the key routes to (feature 066 cross-key rule). The built-in default harness keeps the 065
    text; any other one is named."""
    if key not in table:
        return
    value = table[key]
    name = routed_harness(run, route_key)
    found, _problems = load_harnesses()
    desc = found.get(name)
    if desc is None:
        return
    if isinstance(value, str) and harness_accepts(desc["models"], value):
        return
    rule = harness_rule(desc["models"])
    if name == DEFAULT_HARNESS:
        violations.add(path, f"must be {rule}")
    else:
        violations.add(path, f"is not accepted by harness {name} ({rule})")


def validate_run(run, violations):
    """`[run]` (feature 059). An empty table equals no table."""
    if not isinstance(run, dict):
        violations.add("run", "must be a table")
        return
    for key, value in run.items():
        if key not in RUN_FILE_KEYS:
            violations.add(f"run.{key}", unknown(key, value))
    if "plan_stack" in run:
        stack = string_list(run["plan_stack"], "run.plan_stack", violations)
        for n, entry in enumerate(stack or [], 1):
            if not entry.strip():
                violations.add(f"run.plan_stack[{n}]", "must not be blank")
    if "models" in run:
        models = run_table(run, "models", None, violations)
        for phase, value in (models or {}).items():
            if phase not in RUN_PHASES:
                violations.add(
                    f"run.models.{phase}",
                    f"unknown phase (routed phases: {', '.join(RUN_PHASES)})",
                )
            else:
                run_model(models, phase, f"run.models.{phase}", phase, run, violations)
    if "harness" in run:
        validate_run_harness(run["harness"], violations)
    if "analyze" in run:
        t = run_table(run, "analyze", RUN_ANALYZE, violations)
        if t is not None:
            p = "run.analyze."
            run_bool(t, "auto_remediation", p + "auto_remediation", violations)
            run_choice(
                t, "auto_remediation_threshold", p + "auto_remediation_threshold",
                SEVERITIES, violations, fold=True,
            )
            run_range(
                t, "auto_remediation_attempt_limit", p + "auto_remediation_attempt_limit",
                1, 5, violations,
            )
            run_model(
                t, "auto_remediation_model", p + "auto_remediation_model", "auto_remediation",
                run, violations,
            )
            run_choice(
                t, "auto_remediation_exhaustion_policy", p + "auto_remediation_exhaustion_policy",
                POLICIES, violations, fold=True,
            )
    if "clarify" in run:
        t = run_table(run, "clarify", RUN_CLARIFY, violations)
        if t is not None:
            run_bool(t, "interactive", "run.clarify.interactive", violations)
            run_range(t, "answer_timeout_s", "run.clarify.answer_timeout_s", 60, 86400, violations)
            run_range(t, "max_rounds", "run.clarify.max_rounds", 1, 5, violations)
    if "limits" in run:
        t = run_table(run, "limits", RUN_LIMITS + tuple(RETIRED_RUN_LIMITS), violations)
        if t is not None:
            for key, reason in RETIRED_RUN_LIMITS.items():
                if key in t:
                    violations.add(f"run.limits.{key}", reason)
            for key in RUN_LIMITS:
                run_range(t, key, f"run.limits.{key}", 1, None, violations)
    if "bugfix" in run:
        t = run_table(run, "bugfix", RUN_BUGFIX, violations)
        if t is not None:
            run_range(t, "max_attempts", "run.bugfix.max_attempts", 1, 5, violations)
            run_range(t, "max_refixes", "run.bugfix.max_refixes", 0, 3, violations)
            run_bool(t, "accept_deferred", "run.bugfix.accept_deferred", violations)


def validate_run_harness(table, violations):
    """`[run.harness]` (feature 066): `default` or a routable key, each naming a catalog harness.
    `init` is refused: it runs before this file exists (`scripts/autonomous init --harness`)."""
    if not isinstance(table, dict):
        violations.add("run.harness", "must be a table")
        return
    found, _problems = load_harnesses()
    names = ", ".join(sorted(found))
    for key, value in table.items():
        path = f"run.harness.{key}"
        if key == "init":
            violations.add(
                path,
                "is not routable: init runs before this file exists; "
                "use scripts/autonomous init --harness",
            )
        elif key != "default" and key not in HARNESS_ROUTE_KEYS:
            violations.add(path, f"unknown key (routable keys: {', '.join(HARNESS_ROUTE_KEYS)})")
        elif not isinstance(value, str):
            violations.add(path, "must be a string")
        elif value not in found:
            violations.add(path, f"is not one of {names}")


def run_snapshot(doc):
    """The JSON v1 document for a valid `[run]` table, or None when absent or empty."""
    run = doc.get("run")
    if not isinstance(run, dict):
        return None
    body = {}
    for key, value in run.items():
        if isinstance(value, dict):
            if value:
                body[key] = value
        elif key == "plan_stack":
            body[key] = value
    if not body:
        return None
    return {"version": 1, "run": body}


def manager_context(doc):
    """Cross-table inputs for `volumes.validate` (research R7): the variables set by managers
    (`{VAR: "image.manager[m]"}`, first setter wins) and their `path` entries
    (`[("image.manager[m].path[k]", value)]`). Malformed managers contribute nothing; their own
    violations are already recorded."""
    image = doc.get("image")
    managers = image.get("manager") if isinstance(image, dict) else None
    setters, paths = {}, []
    if not isinstance(managers, list):
        return setters, paths
    for m, entry in enumerate(managers, 1):
        if not isinstance(entry, dict):
            continue
        env = entry.get("env")
        if isinstance(env, dict):
            for var, value in env.items():
                if isinstance(value, str) and volumes.VAR_RE.fullmatch(var):
                    setters.setdefault(var, f"image.manager[{m}]")
        items = entry.get("path")
        if isinstance(items, list):
            for k, value in enumerate(items, 1):
                if isinstance(value, str):
                    paths.append((f"image.manager[{m}].path[{k}]", value))
    return setters, paths


def volume_entries(value, violations):
    """The `[[volume]]` entries, or None after the one violation when not an array of tables."""
    if not isinstance(value, list) or not all(isinstance(v, dict) for v in value):
        violations.add("volume", "must be an array of tables")
        return None
    return value


def validate_image(image, repo, violations):
    for key, value in image.items():
        if key not in IMAGE_KEYS:
            violations.add(f"image.{key}", unknown(key, value))
    if "apt" in image:
        apts = string_list(image["apt"], "image.apt", violations)
        for n, pkg in enumerate(apts or [], 1):
            if not APT_RE.fullmatch(pkg):
                violations.add(f"image.apt[{n}]", "invalid package name")
    if "setup" in image:
        commands(image["setup"], "image.setup", violations)
    decl = None
    if "capabilities" in image:
        decl = validate_capabilities(image["capabilities"], violations)
    cap_vars = capabilities.variables_in_use(decl)
    files = []
    if "manager" in image:
        managers = image["manager"]
        if not isinstance(managers, list) or not all(isinstance(m, dict) for m in managers):
            violations.add("image.manager", "must be an array of tables")
        else:
            names = {}
            setters = {}
            for n, entry in enumerate(managers, 1):
                files += validate_manager(entry, n, repo, names, setters, cap_vars, violations)
    return files, decl


CAPABILITIES_KEY = "image.capabilities"
WEB_TABLE_REASON = 'must be false or a table { playwright = "<MAJOR.MINOR.PATCH>" }'


def validate_capabilities(table, violations):
    """Grammar of data-model.md "Capability declaration". Returns the table, or None when it is
    not a table (the one violation is recorded). Invalid members stay recorded and are ignored
    by the registry's `effective`, which only trusts well-typed values."""
    if not isinstance(table, dict):
        violations.add(CAPABILITIES_KEY, "must be a table")
        return None
    for key, value in table.items():
        k = f"{CAPABILITIES_KEY}.{key}"
        if key == "web":
            validate_web(value, k, violations)
        elif key in ("desktop", "android", "docker"):
            if not isinstance(value, bool):
                violations.add(k, "must be a boolean")
        else:
            violations.add(k, unknown(key, value))
    return table


def validate_web(value, key, violations):
    if value is False:
        return
    if not isinstance(value, dict):
        violations.add(key, WEB_TABLE_REASON)
        return
    for sub, subvalue in value.items():
        if sub != "playwright":
            violations.add(f"{key}.{sub}", "unknown key")
    if "playwright" not in value:
        violations.add(f"{key}.playwright", "is required")
        return
    version = value["playwright"]
    if not isinstance(version, str) or not capabilities.WEB_PLAYWRIGHT_RE.fullmatch(version):
        violations.add(f"{key}.playwright", "must be an exact version MAJOR.MINOR.PATCH")


def validate_manager(entry, n, repo, names, setters, cap_vars, violations):
    base = f"image.manager[{n}]"
    for key, value in entry.items():
        if key not in MANAGER_KEYS:
            violations.add(f"{base}.{key}", unknown(key, value))

    name = entry.get("name")
    if "name" not in entry:
        violations.add(f"{base}.name", "is required")
    elif not isinstance(name, str):
        violations.add(f"{base}.name", "must be a string")
    elif len(name) > volumes.NAME_MAX or not volumes.NAME_RE.fullmatch(name):
        violations.add(f"{base}.name", "must be a lowercase slug of at most 63 characters")
    else:
        names[name] = names.get(name, 0) + 1
        if names[name] == 2:
            violations.add(f"{base}.name", f"{name} is declared more than once")

    for field in ("install", "run"):
        if field not in entry:
            violations.add(f"{base}.{field}", "is required")
        else:
            commands(entry[field], f"{base}.{field}", violations)

    files = []
    if "files" in entry:
        items = string_list(entry["files"], f"{base}.files", violations)
        for k, rel in enumerate(items or [], 1):
            if file_ok(rel, f"{base}.files[{k}]", repo, violations):
                files.append(rel)

    if "path" in entry:
        items = string_list(entry["path"], f"{base}.path", violations)
        for k, value in enumerate(items or [], 1):
            problem = volumes.path_problem(value)
            if problem:
                violations.add(f"{base}.path[{k}]", problem)

    if "env" in entry:
        env = entry["env"]
        if not isinstance(env, dict) or not all(isinstance(v, str) for v in env.values()):
            violations.add(f"{base}.env", "must be a table of strings")
        else:
            for var, value in env.items():
                key = f"{base}.env.{var}"
                if not volumes.VAR_RE.fullmatch(var):
                    violations.add(key, "is not a valid variable name")
                    continue
                reason = volumes.reserved_reason(var)
                if reason:
                    violations.add(key, reason)
                if any(c in value for c in "\0\r\n"):
                    violations.add(key, "value must not contain NUL, CR or LF")
                if var in cap_vars:
                    violations.add(key, f"{var} is set by image.capabilities.{cap_vars[var]}")
                if var in setters and setters[var] != n:
                    violations.add(key, f"{var} is already set by image.manager[{setters[var]}]")
                setters.setdefault(var, n)
    return files


def file_ok(rel, key, repo, violations):
    """True when `rel` is a normalized in-repo regular file present in the checkout."""
    if not rel:
        violations.add(key, "must not be empty")
        return False
    if "\\" in rel or re.match(r"^[A-Za-z]:", rel):
        violations.add(key, f"{rel} is not a relative POSIX path")
        return False
    if rel.startswith("/"):
        violations.add(key, f"{rel} is not relative")
        return False
    if rel != posixpath.normpath(rel) or rel.endswith("/"):
        violations.add(key, f"{rel} is not normalized (no '.', '..', '//' or trailing '/')")
        return False
    if rel == ".." or rel.startswith("../"):
        violations.add(key, f"{rel} is outside the repository")
        return False
    full = os.path.join(repo, rel)
    if not volumes.inside(os.path.realpath(full), os.path.realpath(repo)):
        violations.add(key, f"{rel} is outside the repository")
        return False
    if not os.path.isfile(full):
        violations.add(key, f"{rel} is not a regular file in the checkout")
        return False
    return True


def git_ok(repo, *args):
    return (
        subprocess.run(
            ["git", "-C", repo, *args],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        ).returncode
        == 0
    )


def drift(repo, paths):
    """Distinct paths (in order) that are untracked or differ from HEAD."""
    out = []
    for rel in paths:
        if rel in out:
            continue
        if not git_ok(repo, "ls-files", "--error-unmatch", "--", rel) or not git_ok(
            repo, "diff", "--quiet", "HEAD", "--", rel
        ):
            out.append(rel)
    return out


def cmd_run_defaults(args):
    """Print the validated `[run]` table as JSON v1 (feature 059); nothing when absent or empty."""
    path = os.path.join(args.repo, TARGET_FILE)
    violations = Violations()
    doc = parse(path, violations)
    if doc is not None:
        validate(doc, args.repo, violations)
    if violations:
        print(render_violations(path, violations), file=sys.stderr)
        return EXIT_USAGE
    snapshot = run_snapshot(doc)
    if snapshot is not None:
        print(json.dumps(snapshot, sort_keys=True, separators=(",", ":"), ensure_ascii=False))
    return EXIT_OK


def registry_names(doc):
    """Declared registry names in file order (the table is already validated)."""
    entries = doc.get("registry")
    return [e["name"] for e in entries] if isinstance(entries, list) else []


def write_registry_overlay(path, variables):
    """Compose overlay passing each variable by name (null value) to the agent services only."""
    overlay = {
        "services": {
            service: {"environment": {var: None for var in variables}}
            for service in ("dev", "console", "release")
        }
    }
    volumes.write_private(path, json.dumps(overlay, indent=2) + "\n")


def cmd_registries(args):
    """Feature 060: refuse (85) a declared registry whose host token variable is unusable.

    Prints one variable name per line on success; never prints a value.
    """
    path = os.path.join(args.repo, TARGET_FILE)
    violations = Violations()
    doc = parse(path, violations)
    if doc is not None:
        validate(doc, args.repo, violations)
    if violations:
        print(render_violations(path, violations), file=sys.stderr)
        return EXIT_USAGE
    names = registry_names(doc)
    problems = []
    for name in names:
        var = registry_variable(name)
        value = os.environ.get(var, "")
        if not value:
            problems.append(f"autonomous:   {var} is not set (registry {name})")
        elif len(value) < REGISTRY_TOKEN_MIN:
            problems.append(
                f"autonomous:   {var} is shorter than {REGISTRY_TOKEN_MIN} characters (registry {name})"
            )
    if problems:
        print(
            f"autonomous: {TARGET_FILE} declares registries whose token is missing:", file=sys.stderr
        )
        for line in problems:
            print(line, file=sys.stderr)
        print(
            "autonomous: nothing was started; set the variables on the host and retry",
            file=sys.stderr,
        )
        return EXIT_REGISTRY_TOKEN
    variables = [registry_variable(n) for n in names]
    if args.write_overlay and variables:
        write_registry_overlay(args.write_overlay, variables)
    for var in variables:
        print(var)
    return EXIT_OK


def plural(n, word):
    return f"{n} {word}{'' if n == 1 else 's'}"


def load_declared(repo):
    """`(entries, path)` of the `[[volume]]` table; absent file declares nothing.

    A file that cannot be read as a volume declaration prints the target-file block and
    returns `(None, path)`.
    """
    path = os.path.join(repo, TARGET_FILE)
    if not os.path.lexists(path):
        return [], None
    violations = Violations()
    doc = parse(path, violations)
    entries = []
    if doc is not None:
        entries = volume_entries(doc.get("volume", []), violations) or []
    if violations:
        print(render_violations(path, violations), file=sys.stderr)
        return None, path
    return entries, path


def volume_block(path, problems, stream):
    violations = Violations()
    for key, reason in problems:
        violations.add(key, reason)
    print(render_violations(path, violations), file=stream)


def cmd_volumes_plan(args):
    entries, path = load_declared(args.repo)
    if entries is None:
        return EXIT_USAGE
    if not entries:
        return EXIT_OK
    ctx = json.loads(args.context)
    ctx["repo"] = args.repo
    problems = volumes.validate(entries, {"repo": args.repo})
    if problems:
        volume_block(path, problems, sys.stderr)
        return EXIT_USAGE
    result = volumes.plan(entries, ctx, path)
    if args.write_overlay and "overlay" in result:
        volumes.write_private(args.write_overlay, json.dumps(result["overlay"], indent=2) + "\n")
    if args.records:
        volumes.print_records(result)
    else:
        print(json.dumps(result))
    return EXIT_OK


def cmd_volumes_show(args):
    ctx = json.loads(args.context)
    present = set(json.loads(args.present))
    segment = ctx.get("segment", "")
    entries, path = load_declared(args.repo)
    if entries is None:
        return EXIT_USAGE
    if path is None:
        print(f"autonomous: {args.repo} has no {TARGET_FILE}; no declared volumes")
    else:
        print(f"autonomous: declaration {path}")
        if not entries:
            print("autonomous: no declared volumes")
    declared = set()
    for e in entries:
        name = str(e.get("name", "?"))
        docker = volumes.volume_name(segment, name)
        declared.add(docker)
        state = "present" if docker in present else "absent"
        print(f"autonomous: volume {name}  {e.get('path', '?')}  {state}")
        env = e.get("env")
        for key, value in (env.items() if isinstance(env, dict) else []):
            print(f"autonomous:   {key}={value}")
        dirs = e.get("path_dirs")
        for d in dirs if isinstance(dirs, list) else []:
            print(f"autonomous:   PATH += {d}")
    for docker in sorted(present - declared):
        short = docker.split("_vol-", 1)[-1]
        print(
            f"autonomous: volume {short}  kept, not declared — "
            f"remove with: docker volume rm {docker}"
        )
    problems = volumes.validate(entries, {"repo": args.repo})
    if problems:
        volume_block(path, problems, sys.stdout)
        return EXIT_USAGE
    if entries:
        print(f"autonomous: declaration valid ({plural(len(entries), 'volume')})")
    return EXIT_OK


def cmd_volumes_select(args):
    entries, path = load_declared(args.repo)
    if entries is None:
        return EXIT_USAGE
    problems = volumes.validate(entries, {"repo": args.repo})
    if problems:
        volume_block(path, problems, sys.stderr)
        return EXIT_USAGE
    selected, unknown_names = volumes.select(entries, args.volume)
    if unknown_names:
        declared = ", ".join(e["name"] for e in entries) or "none"
        for n in unknown_names:
            print(f"autonomous: volume {n} is not declared; declared: {declared}", file=sys.stderr)
        return EXIT_USAGE
    for n in selected:
        print(n)
    return EXIT_OK


def build_parser():
    p = argparse.ArgumentParser(prog="target_file.py", description=__doc__)
    sub = p.add_subparsers(dest="command", required=True)
    sp = sub.add_parser("check")
    sp.add_argument("--repo", required=True, help="absolute path of the target checkout")
    sp.add_argument(
        "--print-capabilities",
        action="store_true",
        help="on exit 0, print `web=<v|0> desktop=<0|1> android=<0|1> docker=<0|1>` on stdout",
    )
    hp = sub.add_parser("harness-check")
    hp.add_argument("--harness", default=DEFAULT_HARNESS)
    hp.add_argument("--model")
    rp = sub.add_parser("run-defaults")
    rp.add_argument("--repo", required=True, help="absolute path of the target checkout")
    gp = sub.add_parser("registries")
    gp.add_argument("--repo", required=True, help="absolute path of the target checkout")
    gp.add_argument("--write-overlay", help="write the names-only Compose overlay to this path")
    vp = sub.add_parser("volumes")
    vsub = vp.add_subparsers(dest="volumes_command", required=True)
    for name in ("plan", "show", "select"):
        sp = vsub.add_parser(name)
        sp.add_argument("--repo", required=True, help="absolute path of the target checkout")
        if name in ("plan", "show"):
            sp.add_argument("--context", default="{}", help="instance context (JSON)")
        if name == "plan":
            sp.add_argument("--write-overlay", help="write the Compose overlay to this path")
            sp.add_argument(
                "--records",
                action="store_true",
                help="print tab-separated records for the wrapper instead of JSON",
            )
        if name == "show":
            sp.add_argument("--present", default="[]", help="JSON list of present docker volume names")
        if name == "select":
            sp.add_argument("--volume", action="append", default=[])
    return p


def main(argv=None):
    args = build_parser().parse_args(argv)
    problem = volumes.check_python()
    if problem:
        print(f"autonomous: {TARGET_FILE} needs {problem}", file=sys.stderr)
        return EXIT_USAGE
    if args.command == "volumes":
        return {
            "plan": cmd_volumes_plan,
            "show": cmd_volumes_show,
            "select": cmd_volumes_select,
        }[args.volumes_command](args)
    if args.command == "harness-check":
        return cmd_harness_check(args)
    if args.command == "run-defaults":
        return cmd_run_defaults(args)
    if args.command == "registries":
        return cmd_registries(args)
    return check(args.repo, args.print_capabilities)


if __name__ == "__main__":
    sys.exit(main())
