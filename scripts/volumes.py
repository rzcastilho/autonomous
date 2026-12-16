#!/usr/bin/env python3
"""User-defined persistent volumes: rules, naming and planning (library).

Host-side only, stdlib only. Since feature 058 the declaration is the `[[volume]]`
table of `.autonomous.toml`, read by scripts/target_file.py (`check` and
`volumes plan|show|select`), which imports this module. Contracts:
specs/058-volumes-in-target-file/contracts/.
"""
import json
import os
import posixpath
import re
import sys

MIN_PYTHON = (3, 11)

EXIT_USAGE = 2

# --- reserved variable names (research.md R9) --------------------------------

RESERVED_PREFIXES = ("AUTONOMOUS_", "RELEASE_")

RESERVED_VARIABLES = (
    "PATH",
    "HOME",
    "SHELL",
    "USER",
    "PHX_SERVER",
    "COMPOSE_PROJECT_NAME",
    "DISPLAY",
    "GH_TOKEN",
    "GITHUB_TOKEN",
    "GH_CONFIG_DIR",
    "SSH_AUTH_SOCK",
    "ANTHROPIC_API_KEY",
    "CLAUDE_CODE_OAUTH_TOKEN",
    "ANTHROPIC_DEFAULT_OPUS_MODEL",
    "ANTHROPIC_DEFAULT_SONNET_MODEL",
    "CLAUDE_CONFIG_DIR",
    "MISE_TRUSTED_CONFIG_PATHS",
    "MISE_YES",
    # Account shim for an arbitrary host uid (feature 050, entrypoint `account_identity`).
    "LD_PRELOAD",
    "NSS_WRAPPER_PASSWD",
    "NSS_WRAPPER_GROUP",
)

# Image-set variables an entry may override despite living under a reserved
# prefix or list (FR-008b). Toolchain locations are not reserved at all.
ALLOWED_IMAGE_OVERRIDES = (
    "MISE_DATA_DIR",
    "MIX_HOME",
    "HEX_HOME",
    "PLAYWRIGHT_BROWSERS_PATH",
    # Feature 068: the orchestrator's own MIX_ENV is no longer passed to sessions,
    # so a target may declare its own.
    "MIX_ENV",
)

# --- protected paths (data-model.md "Protected paths") ------------------------

STATE_ROOT_DEFAULT = "/home/autonomous/.autonomous"

STATIC_PROTECTED = (
    "/workspace",
    "/workspace/_build",
    "/workspace/deps",  # redundant with /workspace; kept so violations name it
    "/app",
    "/home/autonomous/.claude",
    "/home/autonomous/.claude.json",
    "/home/autonomous/.claude.host.json",
)

# --- docker naming and labels (research.md R4) --------------------------------

LABEL_KIND = "dev.autonomous.kind"
LABEL_SEGMENT = "dev.autonomous.segment"
LABEL_VOLUME = "dev.autonomous.volume"
KIND_USER_VOLUME = "user-volume"


def volume_name(segment, name):
    return f"autonomous-{segment}_vol-{name}"


def volume_labels(segment, name):
    return {
        LABEL_KIND: KIND_USER_VOLUME,
        LABEL_SEGMENT: segment,
        LABEL_VOLUME: name,
    }


STATIC_LABELS = {
    "/workspace": "orchestrator source",
    "/workspace/_build": "orchestrator build",
    "/workspace/deps": "orchestrator dependencies",
    "/app": "application install",
    "/home/autonomous/.claude": "agent configuration",
    "/home/autonomous/.claude.json": "agent configuration",
    "/home/autonomous/.claude.host.json": "agent configuration",
}


def protected_labelled(ctx):
    """(path, label) pairs protected for one instance; ctx supplies the dynamic ones."""
    dynamic = [
        (ctx.get("repo"), "target repository"),
        (ctx.get("worktree_root"), "worktree root"),
        (ctx.get("state_root") or STATE_ROOT_DEFAULT, "orchestrator state root"),
    ]
    return [(p, label) for p, label in dynamic if p] + [
        (p, STATIC_LABELS[p]) for p in STATIC_PROTECTED
    ]


def protected_paths(ctx):
    """Protected container paths for one instance."""
    return [p for p, _ in protected_labelled(ctx)]


def check_python():
    """Refuse by name when tomllib is unavailable."""
    if sys.version_info < MIN_PYTHON:
        found = ".".join(str(n) for n in sys.version_info[:3])
        return f"python3 >= {MIN_PYTHON[0]}.{MIN_PYTHON[1]} (tomllib); found {found}"
    return None


# --- validate ------------------------------------------------------------------

NAME_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
VAR_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
ENTRY_KEYS = ("name", "path", "env", "path_dirs")
NAME_MAX = 63


def inside(path, root):
    """True when path equals root or lies below it."""
    return path == root or path.startswith(root.rstrip("/") + "/")


def bad_chars(value):
    return any(c in ":," or ord(c) < 32 or ord(c) == 127 for c in value)


def path_problem(value):
    """Why `value` is not an acceptable absolute normalized path, or None."""
    if not isinstance(value, str) or not value:
        return "must be a non-empty string"
    if not value.startswith("/"):
        return f"{value} is not absolute"
    if bad_chars(value):
        return f"{value!r} contains a forbidden character (':', ',' or a control character)"
    if value != "/" and (value != posixpath.normpath(value) or value.endswith("/")):
        return f"{value} is not normalized (no '.', '..', '//' or trailing '/')"
    return None


def reserved_reason(var):
    if var in ALLOWED_IMAGE_OVERRIDES:
        return None
    if var.startswith(RESERVED_PREFIXES):
        return f"{var} is reserved (the {var.split('_')[0]}_ prefix belongs to the orchestrator)"
    if var in RESERVED_VARIABLES:
        return f"{var} is reserved (set by the start sequence)"
    return None


def unknown_kind(value):
    is_table = isinstance(value, dict) or (
        isinstance(value, list) and value and all(isinstance(v, dict) for v in value)
    )
    return "unknown table" if is_table else "unknown key"


def validate(entries, ctx):
    """Return every violation as `(key, reason)`; empty when valid.

    Keys are dotted with 1-based indexes (`volume[n].path`, `volume[n].env.<VAR>`,
    `volume[n].path_dirs[k]`). A rule between two entries is reported once, on the
    later one. Optional ctx fields (research R7): `setters` ({VAR: "image.manager[m]"})
    and `manager_paths` ([(key, path)]); absent means no cross-table rule applies.
    """
    out = []
    protected = protected_labelled(ctx)
    capability_vars = ctx.get("capability_vars") or {}
    ctx_setters = ctx.get("setters") or {}
    manager_paths = [(k, p) for k, p in (ctx.get("manager_paths") or []) if not path_problem(p)]
    names = {}
    var_setters = {}
    valid_paths = []  # (index, path)

    for i, entry in enumerate(entries, 1):
        base = f"volume[{i}]"
        for key, value in entry.items():
            if key not in ENTRY_KEYS:
                out.append((f"{base}.{key}", unknown_kind(value)))

        name = entry.get("name")
        if "name" not in entry:
            out.append((f"{base}.name", "is required"))
        elif not isinstance(name, str):
            out.append((f"{base}.name", "must be a string"))
        elif len(name) > NAME_MAX or not NAME_RE.fullmatch(name):
            out.append((f"{base}.name", "must be a lowercase slug of at most 63 characters"))
        else:
            names[name] = names.get(name, 0) + 1
            if names[name] == 2:
                out.append((f"{base}.name", f"{name} is declared more than once"))

        path = entry.get("path")
        if "path" not in entry:
            out.append((f"{base}.path", "is required"))
        else:
            problem = path_problem(path)
            if problem:
                out.append((f"{base}.path", problem))
            else:
                for prot, what in protected:
                    if inside(path, prot):
                        out.append((f"{base}.path", f"{path} is inside {prot} ({what})"))
                    elif inside(prot, path):
                        out.append((f"{base}.path", f"{path} contains {prot} ({what})"))
                for m, other in valid_paths:
                    if path == other:
                        out.append((f"{base}.path", f"{path} is also volume[{m}].path"))
                    elif inside(path, other):
                        out.append(
                            (f"{base}.path", f"{path} is nested in volume[{m}].path ({other})")
                        )
                    elif inside(other, path):
                        out.append(
                            (f"{base}.path", f"{path} contains volume[{m}].path ({other})")
                        )
                for mkey, mpath in manager_paths:
                    if inside(mpath, path):
                        out.append((f"{base}.path", f"{path} would hide {mkey} ({mpath})"))
                    elif inside(path, mpath):
                        out.append((f"{base}.path", f"{path} is inside {mkey} ({mpath})"))
                valid_paths.append((i, path))

        if "env" in entry:
            env = entry["env"]
            if not isinstance(env, dict) or not all(isinstance(v, str) for v in env.values()):
                out.append((f"{base}.env", "must be a table of strings"))
            else:
                for var, value in env.items():
                    key = f"{base}.env.{var}"
                    if not VAR_RE.fullmatch(var):
                        out.append((key, "is not a valid variable name"))
                        continue
                    reason = reserved_reason(var)
                    if reason:
                        out.append((key, reason))
                    if any(c in value for c in "\0\r\n"):
                        out.append((key, "value must not contain NUL, CR or LF"))
                    if var in capability_vars:
                        # Feature 055 (FR-008): a variable a capability recipe sets has one setter.
                        out.append((key, f"{var} is set by image.capabilities.{capability_vars[var]}"))
                    if var in ctx_setters:
                        out.append((key, f"{var} is already set by {ctx_setters[var]}"))
                    elif var in var_setters and var_setters[var] != i:
                        out.append((key, f"{var} is already set by volume[{var_setters[var]}]"))
                    if var not in ctx_setters:
                        var_setters.setdefault(var, i)

        if "path_dirs" in entry:
            dirs = entry["path_dirs"]
            if not isinstance(dirs, list) or not all(isinstance(d, str) for d in dirs):
                out.append((f"{base}.path_dirs", "must be a list of strings"))
            else:
                own = path if "path" in entry and not path_problem(path) else None
                for k, d in enumerate(dirs, 1):
                    key = f"{base}.path_dirs[{k}]"
                    problem = path_problem(d)
                    if problem:
                        out.append((key, problem))
                    elif own is not None and not inside(d, own):
                        out.append((key, f"{d} is outside the entry's own path {own}"))
    return out


# --- plan ---------------------------------------------------------------------

SERVICES = ("dev", "console", "release")


def image_env_map(image_env):
    """The image's environment as a dict, from a ["K=V", ...] list or a dict."""
    if isinstance(image_env, dict):
        return dict(image_env)
    out = {}
    for item in image_env or []:
        key, _, value = item.partition("=")
        out[key] = value
    return out


def plan(entries, ctx, declaration=""):
    """Normalise the entries and render everything the wrapper applies."""
    segment = ctx["segment"]
    image_env = image_env_map(ctx.get("image_env"))

    volumes = []
    notices = []
    for entry in entries:
        env = [[k, v] for k, v in (entry.get("env") or {}).items()]
        volumes.append(
            {
                "name": entry["name"],
                "path": entry["path"],
                "docker_name": volume_name(segment, entry["name"]),
                "env": env,
                "path_dirs": list(entry.get("path_dirs") or []),
            }
        )
        for key, value in env:
            if key in image_env:
                notices.append(
                    f"volume {entry['name']}: {key} overrides image value "
                    f"{image_env[key]} with {value}"
                )

    result = {"volumes": volumes, "notices": notices}
    if volumes:
        result["overlay"] = overlay(volumes, image_env, declaration)
    return result


def overlay(volumes, image_env, declaration):
    """The Compose overlay (contracts/applied-volumes.md)."""
    path_dirs = [d for v in volumes for d in v["path_dirs"]]

    environment = {}
    for v in volumes:
        for key, value in v["env"]:
            environment[key] = value
    if path_dirs:
        image_path = image_env.get("PATH")
        environment["PATH"] = ":".join(path_dirs + ([image_path] if image_path else []))
    applied = {
        "version": 1,
        "declaration": declaration,
        "volumes": [
            {"name": v["name"], "path": v["path"], "env": v["env"], "path_dirs": v["path_dirs"]}
            for v in volumes
        ],
    }
    environment["AUTONOMOUS_VOLUMES"] = json.dumps(applied, separators=(",", ":"))
    if path_dirs:
        environment["AUTONOMOUS_VOLUME_PATH"] = ":".join(path_dirs)

    mounts = [{"type": "volume", "source": f"vol-{v['name']}", "target": v["path"]} for v in volumes]
    return {
        "services": {
            svc: {"volumes": [dict(m) for m in mounts], "environment": dict(environment)}
            for svc in SERVICES
        },
        "volumes": {
            f"vol-{v['name']}": {"external": True, "name": v["docker_name"]} for v in volumes
        },
    }


def write_private(path, text):
    """Atomic write, mode 0600, parent directory 0700 when created."""
    parent = os.path.dirname(path)
    os.makedirs(parent, mode=0o700, exist_ok=True)
    tmp = f"{path}.tmp.{os.getpid()}"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(text)
    os.replace(tmp, path)


# --- select -------------------------------------------------------------------


def select(entries, names):
    """Declared volume names to reset, in declaration order (research.md R11).

    Returns (selected, unknown). No names selects every declared volume.
    """
    declared = [e["name"] for e in entries]
    if not names:
        return declared, []
    unknown = [n for n in names if n not in declared]
    return [n for n in declared if n in names], unknown


# --- records ------------------------------------------------------------------


def plural(n, word):
    return f"{n} {word}{'' if n == 1 else 's'}"


def print_records(result):
    """Tab-separated records for the shell wrapper (it never parses JSON)."""
    for v in result["volumes"]:
        print(
            "\t".join(
                [
                    "volume",
                    v["name"],
                    v["docker_name"],
                    v["path"],
                    plural(len(v["env"]), "variable"),
                    plural(len(v["path_dirs"]), "path dir"),
                ]
            )
        )
    for notice in result["notices"]:
        print(f"notice\t{notice}")


if __name__ == "__main__":
    print("autonomous: volumes.py is a library; use target_file.py volumes", file=sys.stderr)
    sys.exit(EXIT_USAGE)
