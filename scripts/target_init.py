#!/usr/bin/env python3
"""Host-side checks, commit and report of `scripts/autonomous init` (feature 061).

Subcommands (contracts/init-checks.md):

  snapshot --repo <repo> --state <dir> --attempt <n>
  scope    --state <dir>
  feedback --state <dir> --attempt 1 --check <k>
  commit   --state <dir>
  body     --state <dir> --tag <tag>                 (the pull request body, feature 062)
  report   --state <dir> --outcome published|publish_failed|failed [--reason <r>] [--check <k>]
           [--url <url>] [--worktree-kept <git output>] [--tag <tag>]
  field    --state <dir> --name repo|segment|remote|base|base_ref|fork|branch|worktree
           [--file publish --name status|url|pushed]
  header   --state <dir>                  (the `base` and `worktree` lines of the output)
  session  --state <dir> --attempt <n>    (the `attempt <n>  session ...` line)

Python >= 3.11, stdlib only. State files are read from `--state <dir>`; the target is reached only
through `git`, apart from the git control files `snapshot`/`scope` hash (research R16; never a
working-tree file). Every git call inherits the wrapper's forced `GIT_CONFIG_*`
(`core.fsmonitor=false`, `core.hooksPath=/dev/null`). Running without a subcommand exits 2.

Exit codes: 0 ok, 1 a check failed (stray change, commit mismatch, unresolvable git dir), 2 usage or
git failure.
"""

import argparse
import hashlib
import json
import os
import shlex
import subprocess
import sys
import tomllib

EXIT_OK = 0
EXIT_FAIL = 1
EXIT_USAGE = 2

TARGET_FILE = ".autonomous.toml"
BRANCH = "autonomous-init"
COMMIT_MESSAGE = "chore: add .autonomous.toml (scripts/autonomous init)"
CHECK_NAMES = {
    1: "only .autonomous.toml changed",
    2: "file validates",
    3: "target image builds",
}
STRAY_CLOSING = "only .autonomous.toml may change; every other change is stray"
WORKTREE_CONFIG = "worktrees/init/config.worktree"


def say(line, stream=None):
    print(f"autonomous: {line}", file=stream or sys.stdout)


# ---- state files ------------------------------------------------------------------------------


def state_path(state, name):
    """The one way this program names a file in the state directory."""
    return os.path.join(state, name)


def write_json(path, doc):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(doc, f)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


def read_json(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def read_prepare(state):
    return read_json(state_path(state, "prepare.json"))


def attempts_with(state, suffix):
    """Attempt numbers (1 or 2: the retry budget) that have an `attempt-<n><suffix>` file."""
    return [n for n in (1, 2) if os.path.isfile(state_path(state, f"attempt-{n}{suffix}"))]


# ---- git --------------------------------------------------------------------------------------


def git(cwd, *args, check=False):
    """Run git in `cwd`; returns the CompletedProcess (text, stdout and stderr captured)."""
    proc = subprocess.run(
        ["git", "-C", cwd, *args], capture_output=True, text=True, check=False
    )
    if check and proc.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)} failed: {proc.stderr.strip()}")
    return proc


# ---- gitdir snapshot --------------------------------------------------------------------------


def sha256_or_absent(path):
    if not os.path.isfile(path):
        return "absent"
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def gitdir_files(common_dir):
    """`{relative path: sha256 | "absent"}` of the git control files (research R16)."""
    out = {
        "config": sha256_or_absent(os.path.join(common_dir, "config")),
        "info/attributes": sha256_or_absent(os.path.join(common_dir, "info", "attributes")),
        WORKTREE_CONFIG: sha256_or_absent(os.path.join(common_dir, WORKTREE_CONFIG)),
    }
    hooks = os.path.join(common_dir, "hooks")
    if os.path.isdir(hooks):
        for name in sorted(os.listdir(hooks)):
            out[f"hooks/{name}"] = sha256_or_absent(os.path.join(hooks, name))
    return out


def cmd_snapshot(args):
    proc = git(args.repo, "rev-parse", "--git-common-dir")
    if proc.returncode != 0:
        say(f"cannot resolve the git directory of {args.repo}: {proc.stderr.strip()}", sys.stderr)
        return EXIT_FAIL
    common = proc.stdout.strip()
    if not os.path.isabs(common):
        common = os.path.join(args.repo, common)
    common = os.path.abspath(common)
    write_json(
        state_path(args.state, f"attempt-{args.attempt}.gitdir.json"),
        {"version": 1, "common_dir": common, "files": gitdir_files(common)},
    )
    return EXIT_OK


def gitdir_changes(state):
    """Control files that differ from the newest snapshot (no git invocation)."""
    numbers = attempts_with(state, ".gitdir.json")
    if not numbers:
        return None
    snap = read_json(state_path(state, f"attempt-{numbers[-1]}.gitdir.json"))
    now = gitdir_files(snap["common_dir"])
    changed = [rel for rel in sorted(set(snap["files"]) | set(now))
               if snap["files"].get(rel, "absent") != now.get(rel, "absent")]
    return changed


# ---- scope (check 1) --------------------------------------------------------------------------


def porcelain_entries(output):
    """Entries of `status --porcelain=v1 -z`: `(xy, path, orig_path | None)`."""
    parts = output.split("\0")
    entries = []
    i = 0
    while i < len(parts):
        item = parts[i]
        i += 1
        if len(item) < 4:
            continue
        xy, path = item[:2], item[3:]
        orig = None
        if "R" in xy or "C" in xy:
            orig = parts[i] if i < len(parts) else None
            i += 1
        entries.append((xy, path, orig))
    return entries


def cmd_scope(args):
    prepare = read_prepare(args.state)
    worktree, fork = prepare["worktree"], prepare["fork"]

    lines = [f"gitdir {rel}" for rel in (gitdir_changes(args.state) or [])]
    if lines:
        return finish_scope(lines)

    head = git(worktree, "symbolic-ref", "-q", "HEAD")
    if head.returncode != 0:
        lines.append("branch (detached)")
    else:
        name = head.stdout.strip().removeprefix("refs/heads/")
        if name != BRANCH:
            lines.append(f"branch {name}")

    log = git(worktree, "log", "--reverse", "--format=%h %s", f"{fork}..HEAD")
    if log.returncode != 0:
        say(f"git log failed: {log.stderr.strip()}", sys.stderr)
        return EXIT_USAGE
    lines += [f"commit {row}" for row in log.stdout.splitlines() if row]

    status = git(worktree, "status", "--porcelain=v1", "-z", "--untracked-files=all")
    if status.returncode != 0:
        say(f"git status failed: {status.stderr.strip()}", sys.stderr)
        return EXIT_USAGE
    for xy, path, orig in porcelain_entries(status.stdout):
        if orig is None:
            if path != TARGET_FILE:
                lines.append(f"{xy} {path}")
        elif path != TARGET_FILE or orig != TARGET_FILE:
            lines.append(f"{xy} {orig} -> {path}")
    return finish_scope(lines)


def finish_scope(lines):
    if not lines:
        return EXIT_OK
    for line in lines:
        print(line)
    print(STRAY_CLOSING)
    return EXIT_FAIL


# ---- feedback ---------------------------------------------------------------------------------


def cmd_feedback(args):
    """The first failing check's text, for the retry prompt (data-model `Feedback`)."""
    captured = state_path(args.state, f"attempt-{args.attempt}.check{args.check}.txt")
    with open(captured, encoding="utf-8") as f:
        text = f.read()
    path = state_path(args.state, f"attempt-{args.attempt}.feedback.txt")
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(f"check {args.check} ({CHECK_NAMES[args.check]}) failed:\n{text}")
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)
    return EXIT_OK


# ---- commit -----------------------------------------------------------------------------------


def cmd_commit(args):
    worktree = read_prepare(args.state)["worktree"]
    steps = [
        ("add", "-f", "--", TARGET_FILE),
        (
            "-c", "user.name=autonomous", "-c", "user.email=orchestrator@speckit.local",
            "commit", "--no-verify", "-m", COMMIT_MESSAGE, "--", TARGET_FILE,
        ),
    ]
    for step in steps:
        proc = git(worktree, *step)
        if proc.returncode != 0:
            say(f"git {step[0] if step[0] != '-c' else 'commit'} failed: "
                f"{(proc.stderr or proc.stdout).strip()}", sys.stderr)
            return EXIT_FAIL
    shown = git(worktree, "show", "--name-status", "--format=", "HEAD")
    if shown.returncode != 0 or shown.stdout.strip() != f"A\t{TARGET_FILE}":
        say(f"the commit does not add exactly {TARGET_FILE}: {shown.stdout.strip()}", sys.stderr)
        return EXIT_FAIL
    return EXIT_OK


# ---- body (feature 062, contracts/init-pr-body.md) -------------------------------------------

BODY_LIMIT = 60000
NO_RATIONALE = "no rationale given"
REGISTRY_TOKEN_PREFIX = "AUTONOMOUS_REGISTRY_TOKEN_"
BODY_INTRO = (
    "## What this is\n\n"
    "`.autonomous.toml` tells the autonomous orchestrator how to build the container image its sessions run\n"
    "in for this repository, and the run defaults for this target. An agent wrote it with\n"
    "`scripts/autonomous init`; the orchestrator validated it and built the target image from it.\n"
)
BODY_CUT_NOTE = "Some sections were cut to fit the pull request size limit."
BODY_EMPTY = "The file declares no image or run settings: the repository gave no evidence for any."
# (closing heading key, body heading), the fixed order of data-model.md PullRequestBody
BODY_SECTIONS = (
    ("image.manager", "Managers"),
    ("image.apt", "System packages"),
    ("image.capabilities", "Capabilities"),
    ("image.setup", "Setup steps"),
    ("volume", "Volumes"),
    ("registry", "Registries"),
    ("run", "Run defaults"),
)


def declared_keys(doc):
    """The closing keys of the sections the file declares, in the fixed order."""
    image = doc.get("image") if isinstance(doc.get("image"), dict) else {}
    caps = image.get("capabilities") if isinstance(image.get("capabilities"), dict) else {}
    present = {
        "image.manager": bool(image.get("manager")),
        "image.apt": bool(image.get("apt")),
        "image.capabilities": any(bool(v) for v in caps.values()),
        "image.setup": bool(image.get("setup")),
        "volume": bool(doc.get("volume")),
        "registry": bool(doc.get("registry")),
        "run": bool(doc.get("run")),
    }
    return [key for key, _ in BODY_SECTIONS if present[key]]


def closing_sections(closing):
    """`{heading text: text}` of the closing message: exact trimmed `## ` headings, text to the next
    `## ` line or the end. Repeated headings keep the first."""
    sections, current, lines = {}, None, []
    for line in (closing or "").splitlines():
        if line.startswith("## "):
            if current is not None and current not in sections:
                sections[current] = "\n".join(lines).strip()
            current, lines = line[3:].strip(), []
        elif current is not None:
            lines.append(line)
    if current is not None and current not in sections:
        sections[current] = "\n".join(lines).strip()
    return sections


def covered_managers(text, names):
    """Names with a line that starts with them (list marker and backticks stripped) and then ends or
    continues with a non-name character."""
    found = set()
    for raw in text.splitlines():
        line = raw.strip()
        for marker in ("- ", "* "):
            if line.startswith(marker):
                line = line[len(marker):].lstrip()
                break
        line = line.replace("`", "")
        for name in names:
            if line.startswith(name):
                rest = line[len(name):]
                if rest == "" or not (rest[0].isalnum() or rest[0] in "_."):
                    found.add(name)
    return found


def section_lines(key, doc, closing):
    """Cuttable lines of one declared section, plus fixed lines that follow them."""
    text = closing.get(key, "")
    lines = text.splitlines() if text else []
    fixed = []
    if key == "image.manager":
        names = [m.get("name") for m in doc["image"]["manager"] if m.get("name")]
        missing = [n for n in names if n not in covered_managers(text, names)]
        fixed = [f"- {n}: {NO_RATIONALE}" for n in missing]
        if not lines and not fixed:
            lines = [NO_RATIONALE]
    elif not lines:
        lines = [NO_RATIONALE]
    if key == "registry":
        fixed = ["", "| name | ecosystem | token variable |", "|------|-----------|----------------|"]
        for entry in doc["registry"]:
            name = str(entry.get("name", ""))
            variable = REGISTRY_TOKEN_PREFIX + name.upper().replace("-", "_")
            fixed.append(f"| {name} | {entry.get('ecosystem', '')} | `{variable}` |")
    return lines, fixed


def render_body(parts, cut, tag, repo):
    out = [BODY_INTRO.rstrip("\n")]
    if any(p["cut_at"] is not None for p in parts):
        out += ["", BODY_CUT_NOTE]
    if not parts:
        out += ["", BODY_EMPTY]
    for p in parts:
        out += ["", f"## {p['title']}", ""]
        out += p["lines"]
        if p["cut_at"] is not None:
            out.append(f"(cut at {p['cut_at']} lines; full text in {cut})")
        out += p["fixed"]
    out += [
        "",
        "## Proof",
        "",
        f"Target image built from this file: `{tag}`.",
        "",
        "## When it takes effect",
        "",
        "The file takes effect once it is in the operator's checkout (merge this pull request and pull) and the",
        f"orchestrator container is started again (`scripts/autonomous console --target {repo}`).",
    ]
    return "\n".join(out) + "\n"


def build_body(doc, closing_text, conversation, tag, repo):
    closing = closing_sections(closing_text)
    titles = dict(BODY_SECTIONS)
    parts = []
    for key in declared_keys(doc):
        lines, fixed = section_lines(key, doc, closing)
        parts.append({"title": titles[key], "lines": lines, "fixed": fixed, "cut_at": None})

    body = render_body(parts, conversation, tag, repo)
    while len(body.encode("utf-8")) > BODY_LIMIT:
        # Cut the longest section at a line boundary; reserve room for the notices.
        cuttable = [p for p in parts if p["lines"]]
        if not cuttable:
            break
        longest = max(cuttable, key=lambda p: sum(len(l.encode("utf-8")) + 1 for l in p["lines"]))
        excess = len(body.encode("utf-8")) - BODY_LIMIT + 400
        kept = list(longest["lines"])
        while kept and excess > 0:
            excess -= len(kept.pop().encode("utf-8")) + 1
        longest["lines"], longest["cut_at"] = kept, len(kept)
        body = render_body(parts, conversation, tag, repo)
    return body


def cmd_body(args):
    state = args.state
    prepare = read_prepare(state)
    with open(os.path.join(prepare["worktree"], TARGET_FILE), "rb") as f:
        doc = tomllib.load(f)
    sessions = session_records(state)
    last = sessions[-1] if sessions else {}
    conversations = last.get("conversations") or []
    conversation = conversations[-1] if conversations else "(not captured)"
    body = build_body(doc, last.get("closing"), conversation, args.tag, prepare["repo"])
    path = state_path(state, "pr-body.md")
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(body)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)
    return EXIT_OK


# ---- report -----------------------------------------------------------------------------------


def session_records(state):
    return [read_json(state_path(state, f"attempt-{n}.session.json"))
            for n in attempts_with(state, ".session.json")]


def money(value):
    return f"${value:.2f}"


def failure_headline(reason, check, sessions):
    if reason == "check_failed":
        name = CHECK_NAMES.get(check, "")
        return f"check {check} ({name}) failed twice"
    if reason == "session_failed":
        failed = [s["attempt"] for s in sessions if s.get("status") != "ok"]
        return f"attempt {failed[-1] if failed else len(sessions) or 1} session failed"
    if reason == "commit_failed":
        return "commit failed"
    if reason == "interrupted":
        return "interrupted"
    return reason or "unknown failure"


PUBLISH_REASON_LINES = {
    "body": "the pull request body could not be built",
    "interrupted": "interrupted while publishing",
    "publish_container": "the publish container ended without a result",
}


def read_publish(state):
    if not os.path.isfile(state_path(state, "publish.json")):
        return None
    return read_json(state_path(state, "publish.json"))


def cmd_report(args):
    state = args.state
    sessions = session_records(state)
    conversations = [c for s in sessions for c in s.get("conversations", [])]
    cost = sum(s.get("cost_usd", 0) for s in sessions)
    # 065: the weakest source among the sessions (estimate < tokens < actual).
    order = {"estimate": 0, "tokens": 1, "actual": 2}
    source = min(
        (s.get("cost_source") if s.get("cost_source") in order else "estimate" for s in sessions),
        key=order.get,
        default="estimate",
    )
    shown_source = {"actual": "reported", "tokens": "from tokens", "estimate": "estimate"}[source]
    attempts = len(attempts_with(state, ".gitdir.json")) or len(sessions) or 1

    prepare = read_prepare(state) if os.path.isfile(state_path(state, "prepare.json")) else None
    worktree = prepare["worktree"] if prepare else None
    repo = prepare["repo"] if prepare else None
    remote = prepare["remote"] if prepare else None
    publish = read_publish(state)
    if args.outcome == "published" and not args.url:
        say("report: --outcome published needs --url", sys.stderr)
        return EXIT_USAGE
    committed = args.outcome in ("published", "publish_failed")

    # The worktree is gone after a published run, so the commit is read from the branch.
    commit = None
    if committed:
        proc = git(repo, "rev-parse", BRANCH)
        commit = proc.stdout.strip() if proc.returncode == 0 else None
        short = git(repo, "rev-parse", "--short", BRANCH).stdout.strip() if commit else ""
        say(f"committed {short} on {BRANCH} (adds {TARGET_FILE})")
    else:
        headline = failure_headline(args.reason, args.check, sessions)
        say(f"init did not produce a proven file: {headline}")
        if worktree:
            say(f"worktree kept for inspection: {worktree} (branch {BRANCH}, nothing committed)")

    pushed = None
    worktree_removed = None
    if args.outcome == "published":
        pushed, worktree_removed = True, not args.worktree_kept
        say(f"pushed   {BRANCH} to {remote}")
        say(f"pull request {args.url}")
        if worktree_removed:
            say(f"worktree removed {worktree} (branch {BRANCH} kept: it is the pull request's head)")
        else:
            say(f"worktree kept {worktree}: {args.worktree_kept}; "
                f"remove it with: git -C {repo} worktree remove --force {worktree}")
    elif args.outcome == "publish_failed":
        pushed = publish.get("pushed") if publish else None
        if args.reason in PUBLISH_REASON_LINES:
            say(f"publish failed: {PUBLISH_REASON_LINES[args.reason]}")
        say(f"publish failed; branch {BRANCH} and worktree {worktree} kept, the commit is unchanged")

    say("conversations")
    for path in conversations:
        say(f"  {path}")
    if args.tag:
        say(f"proof    {args.tag}")
    say(f"cost     {money(cost)} ({shown_source})")

    if args.outcome == "published":
        say(f"next     review and merge the pull request, pull it into {repo}, then start with: "
            f"scripts/autonomous console --target {repo}")
    elif args.outcome == "publish_failed":
        if not (publish and publish.get("pushed") is True):
            say(f"next     git -C {repo} push {remote} {BRANCH}")
        base = prepare["base"]
        if os.path.isfile(state_path(state, "pr-body.md")):
            tail = f"--title {shlex.quote(COMMIT_MESSAGE)} --body-file {state_path(state, 'pr-body.md')}"
        else:
            tail = "--fill"
        say(f"next     cd {repo} && gh pr create --head {BRANCH} --base {base} {tail}")
    elif prepare:
        say("next     read the conversations; remove the leftover with: "
            f"git -C {prepare['repo']} worktree remove {worktree} && "
            f"git -C {prepare['repo']} branch -D {BRANCH}")
    else:
        say("next     read the conversations, fix the cause and run init again")

    reason = args.reason if args.outcome != "published" else None
    if args.outcome == "publish_failed" and not reason and publish:
        reason = publish.get("status")
    write_json(
        state_path(state, "result.json"),
        {
            "version": 1,
            "outcome": args.outcome,
            "branch": BRANCH if prepare else None,
            "worktree": worktree,
            "commit": commit,
            "reason": reason,
            "failed_check": args.check if args.reason == "check_failed" else None,
            "attempts": attempts,
            "conversations": conversations,
            "cost_usd": cost,
            "cost_source": source,
            "pr_url": args.url if args.outcome == "published" else None,
            "pushed": pushed,
            "worktree_removed": worktree_removed,
        },
    )
    return EXIT_OK


# ---- small readers for the wrapper ------------------------------------------------------------


PREPARE_FIELDS = ("repo", "segment", "remote", "base", "base_ref", "fork", "branch", "worktree")


PUBLISH_FIELDS = ("status", "url", "pushed")


def cmd_field(args):
    if args.file == "publish":
        record = read_publish(args.state)
        if record is None or args.name not in PUBLISH_FIELDS or record.get(args.name) is None:
            say(f"field: publish.json has no {args.name}", sys.stderr)
            return EXIT_USAGE
        print(record[args.name])
        return EXIT_OK
    print(read_prepare(args.state)[args.name])
    return EXIT_OK


def cmd_header(args):
    prepare = read_prepare(args.state)
    say(f"base     {prepare['base_ref']} @ {prepare['fork'][:7]}")
    say(f"worktree {prepare['worktree']}")
    return EXIT_OK


def cmd_session(args):
    record = read_json(state_path(args.state, f"attempt-{args.attempt}.session.json"))
    status = "ok" if record.get("status") == "ok" else f"failed: {record.get('reason')}"
    conversations = record.get("conversations") or []
    last = conversations[-1] if conversations else "(not captured)"
    say(f"attempt {args.attempt}  session {status}  (conversation {last})")
    return EXIT_OK


# ---- entry ------------------------------------------------------------------------------------


def build_parser():
    parser = argparse.ArgumentParser(prog="target_init.py")
    sub = parser.add_subparsers(dest="cmd")

    p = sub.add_parser("snapshot")
    p.add_argument("--repo", required=True)
    p.add_argument("--state", required=True)
    p.add_argument("--attempt", type=int, required=True)

    p = sub.add_parser("scope")
    p.add_argument("--state", required=True)

    p = sub.add_parser("feedback")
    p.add_argument("--state", required=True)
    p.add_argument("--attempt", type=int, choices=(1,), required=True)
    p.add_argument("--check", type=int, choices=(1, 2, 3), required=True)

    p = sub.add_parser("commit")
    p.add_argument("--state", required=True)

    p = sub.add_parser("body")
    p.add_argument("--state", required=True)
    p.add_argument("--tag", required=True)

    p = sub.add_parser("report")
    p.add_argument("--state", required=True)
    p.add_argument("--outcome", choices=("published", "publish_failed", "failed"), required=True)
    p.add_argument(
        "--reason",
        choices=(
            "session_failed", "check_failed", "commit_failed", "interrupted", "body",
            "publish_container",
        ),
    )
    p.add_argument("--check", type=int, choices=(1, 2, 3))
    p.add_argument("--url")
    p.add_argument("--worktree-kept")
    p.add_argument("--tag")

    p = sub.add_parser("field")
    p.add_argument("--state", required=True)
    p.add_argument("--name", choices=PREPARE_FIELDS + PUBLISH_FIELDS, required=True)
    p.add_argument("--file", choices=("prepare", "publish"), default="prepare")

    p = sub.add_parser("header")
    p.add_argument("--state", required=True)

    p = sub.add_parser("session")
    p.add_argument("--state", required=True)
    p.add_argument("--attempt", type=int, choices=(1, 2), required=True)
    return parser


COMMANDS = {
    "snapshot": cmd_snapshot,
    "scope": cmd_scope,
    "feedback": cmd_feedback,
    "commit": cmd_commit,
    "body": cmd_body,
    "report": cmd_report,
    "field": cmd_field,
    "header": cmd_header,
    "session": cmd_session,
}


def main(argv=None):
    parser = build_parser()
    try:
        args = parser.parse_args(argv)
    except SystemExit as e:
        return EXIT_USAGE if e.code not in (0, None) else EXIT_OK
    if args.cmd is None:
        parser.print_usage(sys.stderr)
        return EXIT_USAGE
    try:
        return COMMANDS[args.cmd](args)
    except (OSError, ValueError, KeyError, RuntimeError) as e:
        say(f"{args.cmd}: {e}", sys.stderr)
        return EXIT_USAGE


if __name__ == "__main__":
    sys.exit(main())
