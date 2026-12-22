#!/usr/bin/env python3
"""Target image build (feature 053): an image per target, built from `.autonomous.toml`.

Host-side only, stdlib only. Called by scripts/autonomous after `target_file.py check`
passed and the instance segment is known. Contracts:
specs/053-target-image-build/contracts/.

  target_image.py ensure --repo <abs target> --segment <segment> --base <image ref> \
                         --state-root <abs state root>

stdout: the image tag (exit 0 only). stderr: every human line.
Exit 0 tag ready, 1 the engine could not be queried, 2 usage or Python older than 3.11,
84 the image build failed or a registry token was found in a layer (feature 060).
"""
import argparse
import fcntl
import hashlib
import importlib.util
import io
import json
import os
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile

EXIT_OK = 0
EXIT_ENGINE = 1
EXIT_USAGE = 2
EXIT_BUILD_FAILED = 84

TARGET_FILE = ".autonomous.toml"

# Generator version. Raise it whenever the generated Dockerfile shape changes: a recipe the
# orchestrator decides (and the file does not) must still produce a new tag.
# 2: a manager's `env` and `path` precede its own `install` and `run` (feature 073).
G = 2

BUILD_HOME = "/opt/autonomous/home"
TARGET_ROOT = "/opt/autonomous/target"
AGENT_CLI = "/usr/bin/claude"
NOBODY = "65534"


def load_sibling(name):
    """Load scripts/<name>.py by path (works under `python3 -I`)."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), name + ".py")
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


volumes = load_sibling("volumes")
capabilities = load_sibling("capabilities")
target_file = load_sibling("target_file")


def say(message):
    print(f"autonomous: {message}", file=sys.stderr, flush=True)


# ---- inputs, hash, tag -------------------------------------------------------------


def canonical(value):
    """Canonical JSON: sorted table keys, arrays in order, no whitespace."""
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def sha256_hex(data):
    if isinstance(data, str):
        data = data.encode("utf-8")
    return hashlib.sha256(data).hexdigest()


def sanitize_segment(segment):
    """Lowercase, anything outside [a-z0-9._-] becomes '-'."""
    return re.sub(r"[^a-z0-9._-]", "-", segment.lower())


def load_target_file(repo):
    import tomllib

    with open(os.path.join(repo, TARGET_FILE), "rb") as f:
        return tomllib.load(f)


def manager_file_digests(repo, image):
    """[[manager name, rel path, sha256(bytes)], ...] in manager order, then `files` order."""
    out = []
    for manager in image.get("manager", []):
        for rel in manager.get("files", []):
            with open(os.path.join(repo, rel), "rb") as f:
                out.append([manager["name"], rel, sha256_hex(f.read())])
    return out


def capability_inputs(decl):
    """`[[name, params, recipe_digest], ...]` for the capabilities in use, in registry order.

    Only recipes in use are read, so editing a recipe that is not in use never changes a tag
    (FR-010, SC-005).
    """
    out = []
    for name in capabilities.in_use(decl):
        params = capabilities.params_for(name, decl)
        out.append([name, params, capabilities.recipe_digest(name, params)])
    return out


class Plan:
    """Everything derived from the target file and the base: inputs, tag, labels."""

    def __init__(self, repo, segment, base_id, doc):
        self.repo = repo
        self.segment = segment
        self.base_id = base_id
        raw_image = doc.get("image", {})
        # Feature 055: `capabilities` is not part of the hashed `image` value; the recipes in
        # use enter the inputs below instead, so a file with no table (or an all-`false` one)
        # keeps the 053 tag (SC-004).
        self.image = {k: v for k, v in raw_image.items() if k != "capabilities"}
        # Feature 060: `[[registry]]` is deliberately outside `inputs`, `G` and the labels, so a
        # registry-only edit reuses the image (FR-009) and a file without one is unchanged (FR-015).
        self.registries = [
            (r["name"], target_file.registry_variable(r["name"])) for r in doc.get("registry", [])
        ]
        self.registry_meta = [
            {"name": r["name"], "ecosystem": r["ecosystem"], "url": r["url"]}
            for r in doc.get("registry", [])
        ]
        self.capabilities = capability_inputs(raw_image.get("capabilities"))
        self.files = manager_file_digests(repo, self.image)
        self.inputs = {
            "generator": G,
            "base": base_id,
            "image": self.image,
            "files": self.files,
        }
        if self.capabilities:
            self.inputs["capabilities"] = self.capabilities
        self.hash = sha256_hex(canonical(self.inputs))
        self.hash16 = self.hash[:16]
        self.repository = f"autonomous-target-{sanitize_segment(segment)}"
        self.tag = f"{self.repository}:{self.hash16}"
        self.categories = {
            "base": base_id,
            "packages": sha256_hex(canonical(self.image.get("apt", []))),
            "managers": sha256_hex(
                canonical({"manager": self.image.get("manager", []), "files": self.files})
            ),
            "setup": sha256_hex(canonical(self.image.get("setup", []))),
            "capabilities": sha256_hex(canonical(self.capabilities)),
        }

    @property
    def labels(self):
        labels = {
            "dev.autonomous.kind": "target-image",
            "dev.autonomous.segment": self.segment,
        }
        for name, value in self.categories.items():
            labels[f"dev.autonomous.target.{name}"] = value
        return labels

    def managers(self):
        return self.image.get("manager", [])

    def path_entries(self):
        """Every manager `path` entry, in file order."""
        return [p for m in self.managers() for p in m.get("path", [])]


# ---- docker ------------------------------------------------------------------------


def docker_out(*args):
    """Stripped stdout of a docker call, or None when it fails."""
    proc = subprocess.run(["docker", *args], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    return proc.stdout.strip() if proc.returncode == 0 else None


def inspect_base(base):
    """(image ID, user, workdir) of the base image; exits 1 when it cannot be inspected."""
    image_id = docker_out("image", "inspect", "-f", "{{.Id}}", base)
    if not image_id:
        say(f"could not inspect base image {base}")
        sys.exit(EXIT_ENGINE)
    config = docker_out("image", "inspect", "-f", "{{.Config.User}}|{{.Config.WorkingDir}}", base)
    user, _, workdir = (config or "|").partition("|")
    return image_id, user, workdir


# ---- Dockerfile --------------------------------------------------------------------


def q(value):
    """A Dockerfile double-quoted value: backslash, quote and `$` escaped."""
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"').replace("$", "\\$") + '"'


def exec_form(command, env=()):
    """Exec-form `RUN` argv; `env` is extra `NAME=value` words (a recipe's parameters)."""
    return json.dumps(["/usr/bin/env", f"HOME={BUILD_HOME}", *env, "/bin/sh", "-ec", command])


class Dockerfile:
    """Accumulates instructions and the step table.

    BuildKit numbers FROM, RUN, COPY and WORKDIR (`[k/n]`); the legacy builder numbers every
    instruction (`Step k/n`). Each step records both ordinals and the label that is printed
    and named on failure (None for steps that are not printed).
    """

    def __init__(self):
        self.lines = []
        self.steps = []
        self._buildkit = 0
        self._legacy = 0

    def add(self, text, counted=True, label=None, step=True):
        self.lines.append(text)
        self._legacy += 1
        if counted:
            self._buildkit += 1
        if step:
            self.steps.append(
                {
                    "buildkit": self._buildkit if counted else None,
                    "legacy": self._legacy,
                    "label": label,
                }
            )

    def run(self, command, label, env=(), registries=()):
        """`RUN` step. With `registries` (feature 060) the step gets one secret mount per
        registry and a prelude exporting each token for this step's process only."""
        if registries:
            mounts = " ".join(
                f"--mount=type=secret,id={name},required=true" for name, _var in registries
            )
            command = registry_prelude(registries) + "\n" + command
            self.add(f"RUN {mounts} {exec_form(command, env)}", label=label)
            return
        self.add(f"RUN {exec_form(command, env)}", label=label)

    def table(self):
        return self.steps

    def text(self):
        return "\n".join(self.lines) + "\n"


def registry_prelude(registries):
    """Shell lines exporting each registry token from its build secret file (feature 060)."""
    return "\n".join(
        f'{var}="$(cat /run/secrets/{name})"; export {var}' for name, var in registries
    )


SETPRIV = f"setpriv --reuid={NOBODY} --regid={NOBODY} --clear-groups"
PERMISSION_MISS = "permissions miss "


def permissions_check(entries):
    """Shell that proves every manager `path` entry works for an arbitrary non-root UID.

    Run as root: a directory must be searchable by 65534, and every file root can execute
    (`test -x`, symlinks followed) must be executable by 65534 too. The first miss prints
    `permissions miss <entry>: <file>` (the failure block names the step from it) and fails.
    """
    lines = []
    for entry in entries:
        d = shlex.quote(entry)
        lines.append(
            f'{SETPRIV} test -x {d} || {{ echo "{PERMISSION_MISS}"{d}": "{d} >&2; exit 1; }}'
        )
        lines.append(f"for f in {d}/*; do")
        lines.append('  [ -f "$f" ] && [ -x "$f" ] || continue')
        lines.append(
            f'  {SETPRIV} test -x "$f" || {{ echo "{PERMISSION_MISS}"{d}": $f" >&2; exit 1; }}'
        )
        lines.append("done")
    return "\n".join(lines)


def generate(plan, base_ref, base_user, base_workdir):
    """(Dockerfile text, step table) in the normative order of contracts/target-image.md."""
    d = Dockerfile()
    d.add(f"FROM {base_ref}", label=None)
    d.add("USER root", counted=False, step=False)
    labels = " \\\n      ".join(f"{k}={q(v)}" for k, v in plan.labels.items())
    d.add(f"LABEL {labels}", counted=False, step=False)
    d.add(f"RUN mkdir -p {BUILD_HOME} {TARGET_ROOT}", label=None)

    # Feature 055: capability recipes come first, in registry order, before `packages:`.
    for name, params, _digest in plan.capabilities:
        recipe = capabilities.BY_NAME[name]
        if recipe.variables:
            d.add(
                "ENV " + " ".join(f"{k}={q(v)}" for k, v in recipe.variables),
                counted=False,
                step=False,
            )
        if recipe.path_suffix:
            d.add(f'ENV PATH="${{PATH}}:{recipe.path_suffix}"', counted=False, step=False)
        script = recipe.read_script().decode("utf-8")
        words = [f"{var}={params[key]}" for key, var in recipe.params.items() if key in params]
        d.run(script, capabilities.step_label(name, params), env=words)

    apt = plan.image.get("apt", [])
    if apt:
        packages = " ".join(apt)
        d.add(
            "RUN apt-get update && apt-get install -y --no-install-recommends "
            f"{packages} && rm -rf /var/lib/apt/lists/*",
            label=f"packages: {packages}",
        )

    for manager in plan.managers():
        name = manager["name"]
        # Feature 073: `env` and `path` come first, so the manager's own `install` and `run`
        # commands see them (a manager that installs itself into a `path` directory).
        env = manager.get("env", {})
        if env:
            d.add("ENV " + " ".join(f"{k}={q(v)}" for k, v in env.items()), counted=False, step=False)
        path = manager.get("path", [])
        if path:
            d.add(f'ENV PATH="{":".join(p.replace(chr(34), chr(92) + chr(34)) for p in path)}:${{PATH}}"',
                  counted=False, step=False)
        for command in manager.get("install", []):
            d.run(command, f"{name}: {command}", registries=plan.registries)
        for rel in manager.get("files", []):
            d.add(f"COPY {json.dumps(['files/' + rel, TARGET_ROOT + '/' + rel])}", label=None)
        d.add(f"WORKDIR {TARGET_ROOT}", label=None)
        for command in manager.get("run", []):
            d.run(command, f"{name}: {command}", registries=plan.registries)

    for command in plan.image.get("setup", []):
        d.run(command, f"setup: {command}", registries=plan.registries)

    d.add(
        f"ENV AUTONOMOUS_TARGET_PATH={q(':'.join(plan.path_entries()))} CLAUDE_CLI_PATH={q(AGENT_CLI)}",
        counted=False,
        step=False,
    )
    d.add("RUN mkdir -p /opt/autonomous && chmod -R a+rX /opt/autonomous", label="permissions")
    entries = plan.path_entries()
    if entries:
        d.run(permissions_check(entries), "permissions check")
    d.add(
        f"RUN setpriv --reuid={NOBODY} --regid={NOBODY} --clear-groups env HOME=/tmp {AGENT_CLI} --version",
        label="agent CLI check",
    )
    d.add(f"USER {base_user or 'root'}", counted=False, step=False)
    d.add(f"WORKDIR {base_workdir or '/'}", label=None)
    return d.text(), d.table()


def write_context(ctx, plan, dockerfile, steps):
    """Dockerfile, step table and the declared manager files; nothing else."""
    with open(os.path.join(ctx, "Dockerfile"), "w", encoding="utf-8") as f:
        f.write(dockerfile)
    with open(os.path.join(ctx, "steps.json"), "w", encoding="utf-8") as f:
        json.dump(steps, f)
    for _name, rel, _digest in plan.files:
        dest = os.path.join(ctx, "files", rel)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        shutil.copyfile(os.path.join(plan.repo, rel), dest)


# ---- build -------------------------------------------------------------------------

BUILDKIT_STEP = re.compile(r"^#\d+ \[(?:[\w.-]+ )?\s*(\d+)/\d+\] ")
LEGACY_STEP = re.compile(r"^Step (\d+)/\d+ : ")


def step_label(line, steps):
    """(key, label) for a step-start line of either builder, else None."""
    m = BUILDKIT_STEP.match(line)
    field = "buildkit"
    if not m:
        m = LEGACY_STEP.match(line)
        field = "legacy"
    if not m:
        return None
    ordinal = int(m.group(1))
    for step in steps:
        if step[field] == ordinal:
            return (field, ordinal), step["label"]
    return (field, ordinal), None


def registry_secrets(plan):
    """`[(variable, value)]` of the declared registries' tokens (feature 060), longest value first.

    Read from the inherited environment; values shorter than the minimum are never masked
    (the start refused them already).
    """
    found = []
    for _name, var in plan.registries:
        value = os.environ.get(var, "")
        if len(value) >= target_file.REGISTRY_TOKEN_MIN:
            found.append((var, value))
    return sorted(found, key=lambda item: len(item[1]), reverse=True)


def mask_line(line, secrets):
    """Replace every token value in `line` by `[masked:<VARIABLE>]` (longest value first)."""
    if not secrets:
        return line
    names = {value: var for var, value in secrets}
    pattern = re.compile("|".join(re.escape(value) for _var, value in secrets))
    return pattern.sub(lambda m: f"[masked:{names[m.group(0)]}]", line)


def build_log_path(state_root, segment):
    return os.path.join(state_root, "target-images", segment, "build.log")


def label_for(steps, field, ordinal):
    for step in steps:
        if step[field] == ordinal:
            return step["label"]
    return None


VERTEX_START = re.compile(r"^#(\d+) \[(?:[\w.-]+ )?\s*(\d+)/\d+\] ")
VERTEX_DONE = re.compile(r"^#(\d+) DONE\b")
VERTEX_ERROR = re.compile(r"^#(\d+) ERROR\b")
LOG_PREFIX = re.compile(r"^#\d+ \d+\.\d+ ")


class BuildTracker:
    """Follows the build output: prints one line per labelled step, remembers what failed."""

    def __init__(self, steps):
        self.steps = steps
        self.seen = set()
        self.started = []  # (vertex or None, field, ordinal), in start order
        self.done = set()
        self.error_vertex = None

    def feed(self, line):
        m = VERTEX_ERROR.match(line)
        if m and self.error_vertex is None:
            self.error_vertex = m.group(1)
        m = VERTEX_DONE.match(line)
        if m:
            self.done.add(m.group(1))
        found = step_label(line, self.steps)
        if not found:
            return
        key, label = found
        vertex = None
        m = VERTEX_START.match(line)
        if m:
            vertex = m.group(1)
        if key not in self.seen:
            self.seen.add(key)
            self.started.append((vertex, key[0], key[1]))
            if label:
                say(f"step     {label}")

    def failing_step(self):
        """Step of the `ERROR` vertex, else the last started unfinished step, else `build`."""
        if self.error_vertex is not None:
            for vertex, field, ordinal in self.started:
                if vertex == self.error_vertex:
                    label = label_for(self.steps, field, ordinal)
                    if label:
                        return label
        for vertex, field, ordinal in reversed(self.started):
            if vertex in self.done:
                continue
            label = label_for(self.steps, field, ordinal)
            if label:
                return label
            break
        return "build"


def run_build(plan, ctx, steps, log_path):
    """Run `docker build`, streaming output to the log and one line per printed step.

    Returns (exit status, tracker). Argv is fixed: no ssh, build arg, extra context, mount or
    network option, and no secret except one `--secret id=<name>,env=<VAR>` per declared registry
    (features 053, 060). Every output line is masked before it is written or tracked.
    """
    os.makedirs(os.path.dirname(log_path), exist_ok=True)
    secrets = registry_secrets(plan)
    argv = [
        "docker",
        "build",
        "--progress=plain",
        *[arg for name, var in plan.registries for arg in ("--secret", f"id={name},env={var}")],
        "-t",
        plan.tag,
        "-f",
        os.path.join(ctx, "Dockerfile"),
        ctx,
    ]
    tracker = BuildTracker(steps)
    with open(log_path, "w", encoding="utf-8") as log:
        proc = subprocess.Popen(argv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        # Decode here rather than through Popen's text options: an undecodable byte in the
        # build output is replaced, never fatal.
        output = io.TextIOWrapper(proc.stdout, encoding="utf-8", errors="replace")
        try:
            for line in output:
                line = mask_line(line, secrets)
                log.write(line)
                log.flush()
                tracker.feed(line)
            return proc.wait(), tracker
        finally:
            # An interrupt leaves the child running otherwise: stop it before the context goes.
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()


TAIL_LINES = 40


def report_failure(tracker, log_path, step=None):
    """The failure block of contracts/target-image.md; the log is the only source."""
    try:
        with open(log_path, encoding="utf-8", errors="replace") as f:
            lines = f.read().splitlines()
    except OSError:
        lines = []
    step = step or tracker.failing_step()
    if step == "permissions check":
        for line in lines:
            m = re.search(re.escape(PERMISSION_MISS) + r"(.+)$", LOG_PREFIX.sub("", line))
            if m:
                step = f"permissions: {m.group(1)}"
                break
    say(f"image build failed at step: {step}")
    say(f"last {TAIL_LINES} lines of build output:")
    for line in lines[-TAIL_LINES:]:
        print(line, file=sys.stderr)
    sys.stderr.flush()
    say(f"full build log: {log_path}")
    say("nothing was started; fix .autonomous.toml and retry")


# ---- registry token check (feature 060) ----------------------------------------------


class TokenScanner:
    """Streaming search for token values; overlap-safe across chunk boundaries."""

    def __init__(self, secrets):
        self.secrets = [(var, value.encode("utf-8")) for var, value in secrets]
        self.keep = max((len(value) for _var, value in self.secrets), default=1) - 1
        self.tail = b""
        self.hits = []

    def feed(self, chunk):
        window = self.tail + chunk
        for var, value in self.secrets:
            if var not in self.hits and value in window:
                self.hits.append(var)
        self.tail = window[-self.keep :] if self.keep else b""


class Prefixed:
    """Read-only stream that yields `head` first, then `inner` (no seeking needed)."""

    def __init__(self, head, inner):
        self.head = head
        self.inner = inner

    def read(self, size=-1):
        if self.head:
            if size is None or size < 0:
                data, self.head = self.head, b""
                return data + self.inner.read()
            data, self.head = self.head[:size], self.head[size:]
            return data
        return self.inner.read(size)


CHUNK = 1 << 20


def scan_stream(fileobj, secrets, label, found):
    """Scan one byte stream; record `(variable, label)` in `found` for the first hit of each token."""
    scanner = TokenScanner(secrets)
    while True:
        chunk = fileobj.read(CHUNK)
        if not chunk:
            break
        before = len(scanner.hits)
        scanner.feed(chunk)
        for var in scanner.hits[before:]:
            found.append((var, label))
    return scanner


def looks_like_archive(head):
    return head[257:262] == b"ustar" or head[:2] == b"\x1f\x8b"


def scan_layer(fileobj, secrets, found):
    """Scan every regular member of a layer tar; a file inside reports its in-layer path."""
    import tarfile

    with tarfile.open(fileobj=fileobj, mode="r|*") as layer:
        for member in layer:
            if not member.isreg() or member.size == 0:
                continue
            scan_stream(layer.extractfile(member), secrets, member.name, found)


def scan_image(tag, secrets):
    """`[(variable, path)]` of every token found in the saved image `tag`, or None when the
    image could not be read (the caller fails closed)."""
    import tarfile

    found = []
    proc = subprocess.Popen(
        ["docker", "save", tag], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL
    )
    try:
        with tarfile.open(fileobj=proc.stdout, mode="r|") as outer:
            for member in outer:
                if not member.isreg() or member.size == 0:
                    continue
                stream = outer.extractfile(member)
                head = stream.read(512)
                whole = Prefixed(head, stream)
                if looks_like_archive(head):
                    scan_layer(whole, secrets, found)
                else:
                    scan_stream(whole, secrets, member.name, found)
        while proc.stdout.read(CHUNK):
            pass
    except (tarfile.TarError, OSError):
        proc.kill()
        proc.wait()
        return None
    finally:
        proc.stdout.close()
    return found if proc.wait() == 0 else None


def registry_token_check(plan, log_path):
    """Verify no token reached any layer of the freshly built image (FR-008, research R5).

    Returns True when the image is clean. Otherwise removes the image, prints the failure block
    (the layer path, never the value) and returns False.
    """
    secrets = registry_secrets(plan)
    if not secrets:
        return True
    found = scan_image(plan.tag, secrets)
    if found == []:
        return True
    subprocess.run(
        ["docker", "image", "rm", plan.tag], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
    )
    say("image build failed at step: registry token check")
    if found is None:
        say("could not read the built image to verify that no registry token was written to it")
    else:
        seen = set()
        for var, path in found:
            if var not in seen:
                seen.add(var)
                say(f"{var} was written to the image: {path}")
        say("reference the variable instead of writing its value (see docs/runbook.md)")
    say(f"full build log: {log_path}")
    say("nothing was started; fix .autonomous.toml and retry")
    return False


# ---- lock, reuse, what changed -----------------------------------------------------


def acquire_lock(state_root, segment):
    """Per-segment `flock` on build.lock; returns the open file (the lock lives with it).

    The kernel drops the lock with the descriptor, so an interrupted build never leaves it
    held. Another segment uses another file.
    """
    path = os.path.join(state_root, "target-images", segment, "build.lock")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    handle = open(path, "a")
    try:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        say("waiting for another start of this target to build its image")
        fcntl.flock(handle, fcntl.LOCK_EX)
    return handle


def image_exists(ref):
    return (
        subprocess.run(
            ["docker", "image", "inspect", ref], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
        ).returncode
        == 0
    )


CATEGORY_NAMES = [
    ("base", "base"),
    ("capabilities", "capabilities"),
    ("packages", "packages"),
    ("managers", "manager files"),
    ("setup", "setup"),
]
# An image built before feature 055 has no `capabilities` label: it reads as "none in use".
EMPTY_CAPABILITIES_DIGEST = sha256_hex(canonical([]))


def segment_images(segment, exclude_tag):
    """[(created, ref, labels)] of the segment's other target images, newest last."""
    listing = docker_out(
        "image",
        "ls",
        "--filter",
        "label=dev.autonomous.kind=target-image",
        "--filter",
        f"label=dev.autonomous.segment={segment}",
        "--format",
        "{{.Repository}}:{{.Tag}}",
    )
    found = []
    for ref in (listing or "").splitlines():
        ref = ref.strip()
        if not ref or ref == exclude_tag:
            continue
        meta = docker_out("image", "inspect", "-f", "{{.Created}}|{{json .Config.Labels}}", ref)
        if not meta:
            continue
        created, _, raw = meta.partition("|")
        try:
            labels = json.loads(raw) or {}
        except ValueError:
            labels = {}
        found.append((created, ref, labels))
    return sorted(found, key=lambda item: item[0])


def describe_change(plan, others):
    """`first image of this segment` or `changed: <categories>` against the newest other image."""
    if not others:
        return "first image of this segment"
    previous = others[-1][2]
    missing = {"capabilities": EMPTY_CAPABILITIES_DIGEST}
    changed = [
        name
        for key, name in CATEGORY_NAMES
        if previous.get(f"dev.autonomous.target.{key}", missing.get(key))
        != plan.categories[key]
    ]
    return "changed: " + ", ".join(changed or ["image recipe"])


def in_use(ref):
    """True when any container (running or not) was created from `ref`; unknown counts as in use."""
    out = docker_out("ps", "-a", "-q", "--filter", f"ancestor={ref}")
    return out is None or out != ""


def cleanup(segment, keep_tag):
    """Remove the segment's other target images that no container uses (FR-016, FR-018).

    Never `-f`, never another segment's image or the base (the label filter picks only this
    segment's target images). A failure warns and leaves the exit status alone.
    """
    for _created, ref, _labels in segment_images(segment, keep_tag):
        if in_use(ref):
            continue
        removed = subprocess.run(
            ["docker", "image", "rm", ref], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
        )
        if removed.returncode == 0:
            say(f"image    removed {ref}")
        else:
            say(f"warning: could not remove {ref}; it stays until stop --purge")


DECLARED_VERSION = 1


def declared_capabilities(plan):
    """Feature 055: which capabilities are on; the Playwright version only, never recipe text."""
    on = {name: params for name, params, _digest in plan.capabilities}
    return {
        "web": on["web"]["playwright"] if "web" in on else None,
        "desktop": "desktop" in on,
        "android": "android" in on,
        "docker": "docker" in on,
    }


def declared_environment(plan):
    """The JSON v1 object of specs/054 contracts/declared-environment.md, from the same Plan.

    Never carries `install`, `run` or `setup` text: only names, paths, variables and a count.
    """
    doc = {
        "version": DECLARED_VERSION,
        "tag": plan.tag,
        "apt": list(plan.image.get("apt", [])),
        "managers": [
            {
                "name": m["name"],
                "files": list(m.get("files", [])),
                "path": list(m.get("path", [])),
                "env": [[k, v] for k, v in m.get("env", {}).items()],
            }
            for m in plan.managers()
        ],
        "setup_count": len(plan.image.get("setup", [])),
        "capabilities": declared_capabilities(plan),
    }
    # Feature 060 (FR-017): name, ecosystem and URL only, in file order; never scope/variable/value.
    if plan.registry_meta:
        doc["registries"] = [dict(r) for r in plan.registry_meta]
    return doc


def write_declared(plan, path):
    """Atomic write (rename) of the declared environment, file 0600, parent 0700."""
    parent = os.path.dirname(path)
    os.makedirs(parent, mode=0o700, exist_ok=True)
    tmp = f"{path}.tmp.{os.getpid()}"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(declared_environment(plan), f, ensure_ascii=False)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def remove_declared(path):
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass


def ensure(repo, segment, base, state_root, declared_out=None):
    base_id, base_user, base_workdir = inspect_base(base)
    plan = Plan(repo, segment, base_id, load_target_file(repo))
    lock = acquire_lock(state_root, segment)
    try:
        if image_exists(plan.tag):
            say(f"image    {plan.tag} reused")
            if declared_out:
                write_declared(plan, declared_out)
            print(plan.tag)
            return EXIT_OK
        dockerfile, steps = generate(plan, base, base_user, base_workdir)
        log_path = build_log_path(state_root, segment)
        change = describe_change(plan, segment_images(segment, plan.tag))
        ctx = tempfile.mkdtemp(prefix="autonomous-target-image-")
        try:
            write_context(ctx, plan, dockerfile, steps)
            say(f"image    {plan.tag} building ({change})")
            status, tracker = run_build(plan, ctx, steps, log_path)
        finally:
            shutil.rmtree(ctx, ignore_errors=True)
        if status != 0:
            report_failure(tracker, log_path)
            return EXIT_BUILD_FAILED
        if not registry_token_check(plan, log_path):
            return EXIT_BUILD_FAILED
        say(f"image    {plan.tag} built")
        cleanup(segment, plan.tag)
        if declared_out:
            write_declared(plan, declared_out)
        print(plan.tag)
        return EXIT_OK
    finally:
        lock.close()


ENGINE_IMAGE = "autonomous-engine:local"


def build_engine(root, segment, state_root, uid, gid):
    """Build `autonomous-engine:local` when the file asked for the sidecar (feature 055).

    Same lock and log as `ensure`; the base and target images are never touched. Stdout stays
    empty. Contract: specs/055 contracts/target-image-capabilities.md, `engine`.
    """
    lock = acquire_lock(state_root, segment)
    try:
        if image_exists(ENGINE_IMAGE):
            say(f"image    {ENGINE_IMAGE} reused")
            return EXIT_OK
        log_path = build_log_path(state_root, segment)
        os.makedirs(os.path.dirname(log_path), exist_ok=True)
        argv = [
            "docker",
            "build",
            "--progress=plain",
            "--target",
            "engine",
            "--build-arg",
            f"UID={uid}",
            "--build-arg",
            f"GID={gid}",
            "-t",
            ENGINE_IMAGE,
            "-f",
            os.path.join(root, "Dockerfile"),
            root,
        ]
        say(f"image    {ENGINE_IMAGE} building")
        with open(log_path, "w", encoding="utf-8") as log:
            proc = subprocess.Popen(argv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            output = io.TextIOWrapper(proc.stdout, encoding="utf-8", errors="replace")
            try:
                for line in output:
                    log.write(line)
                    log.flush()
                status = proc.wait()
            finally:
                if proc.poll() is None:
                    proc.terminate()
                    try:
                        proc.wait(timeout=10)
                    except subprocess.TimeoutExpired:
                        proc.kill()
                        proc.wait()
        if status != 0:
            report_failure(BuildTracker([]), log_path, step="engine image")
            return EXIT_BUILD_FAILED
        say(f"image    {ENGINE_IMAGE} built")
        return EXIT_OK
    finally:
        lock.close()


def build_parser():
    p = argparse.ArgumentParser(prog="target_image.py", description=__doc__)
    sub = p.add_subparsers(dest="command", required=True)
    sp = sub.add_parser("ensure")
    sp.add_argument("--repo", required=True, help="absolute path of the target checkout")
    sp.add_argument("--segment", required=True, help="instance segment")
    sp.add_argument("--base", required=True, help="base image reference")
    sp.add_argument("--state-root", required=True, help="absolute path of the state root")
    sp.add_argument("--declared-out", help="write the declared environment (JSON v1) to this file")
    ep = sub.add_parser("engine")
    ep.add_argument("--root", required=True, help="absolute path of the orchestrator checkout")
    ep.add_argument("--segment", required=True, help="instance segment")
    ep.add_argument("--state-root", required=True, help="absolute path of the state root")
    ep.add_argument("--uid", required=True, help="build UID")
    ep.add_argument("--gid", required=True, help="build GID")
    return p


def terminate(signum, _frame):
    """SIGTERM/SIGHUP unwind like Ctrl-C so every `finally` (context, lock) still runs."""
    raise SystemExit(128 + signum)


def main(argv=None):
    args = build_parser().parse_args(argv)
    for name in ("SIGTERM", "SIGHUP"):
        signal.signal(getattr(signal, name), terminate)
    problem = volumes.check_python()
    if problem:
        say(f"{TARGET_FILE} needs {problem}")
        if getattr(args, "declared_out", None):
            remove_declared(args.declared_out)
        return EXIT_USAGE
    if args.command == "engine":
        return build_engine(args.root, args.segment, args.state_root, args.uid, args.gid)
    status = EXIT_USAGE
    try:
        status = ensure(args.repo, args.segment, args.base, args.state_root, args.declared_out)
        return status
    finally:
        # A start that does not succeed leaves no declared environment behind (FR-004).
        if status != EXIT_OK and args.declared_out:
            remove_declared(args.declared_out)


if __name__ == "__main__":
    sys.exit(main())
