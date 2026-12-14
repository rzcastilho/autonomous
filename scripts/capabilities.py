#!/usr/bin/env python3
"""Capability registry (feature 055): what `[image.capabilities]` in `.autonomous.toml` can switch on.

Host-side only, stdlib only; loaded by path from `target_file.py`, `target_image.py` and
`volumes.py` consumers (works under `python3 -I`). The registry is the one place that knows,
per capability: its recipe script, parameter schema, image variables, `PATH` suffix, layer
order and step label. Contracts: specs/055-capabilities-in-target-image/.

Print the capabilities in use for a declaration given as JSON on argv (used by the wrapper to
build the volume context):

  capabilities.py variables --declaration '<json of the effective declaration>'

Print the whole registry's image variables and `PATH` suffix (feature 067; the parity test
of `Autonomous.Capability` reads it, no recipe script is read):

  capabilities.py registry
"""
import argparse
import hashlib
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
RECIPE_DIR = os.path.join(HERE, "capabilities")

# `web.playwright` is an exact MAJOR.MINOR.PATCH: no range, tag or prerelease (FR-002, FR-004).
WEB_PLAYWRIGHT_RE = re.compile(r"^\d+\.\d+\.\d+$")


class Recipe:
    """One row of the registry."""

    def __init__(self, name, params=None, variables=(), path_suffix=None):
        self.name = name
        self.script = f"{name}.sh"
        self.params = dict(params or {})  # declaration key -> script environment variable
        self.variables = tuple(variables)  # ((NAME, value), ...) emitted as image ENV
        self.path_suffix = path_suffix  # ":"-joined directories appended to PATH, or None

    @property
    def path(self):
        return os.path.join(RECIPE_DIR, self.script)

    def read_script(self):
        with open(self.path, "rb") as f:
            return f.read()


# Fixed layer order: registry order, web, desktop, android, docker (data-model.md).
REGISTRY = (
    Recipe(
        "web",
        params={"playwright": "PLAYWRIGHT_VERSION"},
        variables=(
            ("PLAYWRIGHT_BROWSERS_PATH", "/opt/ms-playwright"),
            ("PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD", "1"),
            ("NODE_PATH", "/usr/lib/node_modules"),
        ),
    ),
    Recipe("desktop"),
    Recipe(
        "android",
        variables=(
            ("ANDROID_HOME", "/opt/android"),
            ("ANDROID_SDK_ROOT", "/opt/android"),
            ("ANDROID_AVD_HOME", "/opt/android/avd"),
        ),
        path_suffix="/opt/android/cmdline-tools/latest/bin:/opt/android/platform-tools:/opt/android/emulator",
    ),
    Recipe("docker"),
)

NAMES = tuple(r.name for r in REGISTRY)
BY_NAME = {r.name: r for r in REGISTRY}


def canonical(value):
    """Canonical JSON: sorted table keys, arrays in order, no whitespace (as target_image.py)."""
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def sha256_hex(data):
    if isinstance(data, str):
        data = data.encode("utf-8")
    return hashlib.sha256(data).hexdigest()


def effective(decl):
    """Effective declaration `{web: "<v>"|None, desktop: bool, android: bool, docker: bool}`.

    `decl` is the validated `[image.capabilities]` table (or None/{} when absent). `web` is
    `false`/absent or a table with `playwright`; the others are booleans.
    """
    decl = decl or {}
    web = decl.get("web")
    version = web.get("playwright") if isinstance(web, dict) else None
    return {
        "web": version if isinstance(version, str) else None,
        "desktop": decl.get("desktop") is True,
        "android": decl.get("android") is True,
        "docker": decl.get("docker") is True,
    }


def in_use(decl):
    """Names of the capabilities that are on, in registry order."""
    eff = effective(decl)
    return [name for name in NAMES if eff[name] is not None and eff[name] is not False]


def params_for(name, decl):
    """The recipe's parameter values from the declaration, e.g. `{"playwright": "1.49.1"}`."""
    eff = effective(decl)
    if name == "web" and eff["web"] is not None:
        return {"playwright": eff["web"]}
    return {}


def recipe_digest(name, params=None):
    """`sha256(canonical({"script": sha256(script bytes), "env": [...]}))` (data-model.md).

    Reads only the script of the recipe asked for, so a recipe that is not in use is never
    read. Parameters are part of the plan input beside the digest, not of the digest.
    """
    recipe = BY_NAME[name]
    env = [[k, v] for k, v in recipe.variables]
    if recipe.path_suffix:
        env.append(["PATH+", recipe.path_suffix])
    return sha256_hex(canonical({"script": sha256_hex(recipe.read_script()), "env": env}))


def variables_in_use(decl):
    """`{VAR: capability}` over the recipes in use, without `PATH`."""
    out = {}
    for name in in_use(decl):
        for var, _value in BY_NAME[name].variables:
            out[var] = name
    return out


def step_label(name, params=None):
    if name == "web":
        version = (params or {}).get("playwright", "")
        return f"capability: web (playwright {version})"
    return f"capability: {name}"


def registry():
    """`{name: {"variables": [[VAR, value], ...], "path_suffix": str|None}}` for every recipe."""
    return {
        r.name: {"variables": [[k, v] for k, v in r.variables], "path_suffix": r.path_suffix}
        for r in REGISTRY
    }


def print_line(decl):
    """The `--print-capabilities` line: `web=<v|0> desktop=<0|1> android=<0|1> docker=<0|1>`."""
    eff = effective(decl)
    return "web={} desktop={} android={} docker={}".format(
        eff["web"] or "0", int(eff["desktop"]), int(eff["android"]), int(eff["docker"])
    )


def build_parser():
    p = argparse.ArgumentParser(prog="capabilities.py", description=__doc__)
    sub = p.add_subparsers(dest="command", required=True)
    sp = sub.add_parser("variables", help="print {VAR: capability} as JSON for a declaration")
    sp.add_argument("--declaration", default="{}", help="the [image.capabilities] table as JSON")
    sub.add_parser("registry", help="print every capability's variables and PATH suffix as JSON")
    return p


def main(argv=None):
    args = build_parser().parse_args(argv)
    if args.command == "variables":
        print(json.dumps(variables_in_use(json.loads(args.declaration)), sort_keys=True))
    elif args.command == "registry":
        print(json.dumps(registry(), sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
