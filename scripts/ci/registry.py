#!/usr/bin/env python3
"""Release helpers for the CI/CD pipeline (feature 049, contracts/workflows.md).

Stdlib only, python >= 3.11.

  version   --mix mix.exs
  tags      --kind edge|version --sha <40hex> [--version X.Y.Z]
  retention --versions-json <file> --now <iso> --max-age-days N          (pure)
  retention --org <org> | --user <user> --package <name>... --max-age-days N [--apply]   (API)

Exit: 0 ok, 1 failed check / API error, 2 bad arguments.
"""

import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone

SEMVER = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+$")
SHA40 = re.compile(r"^[0-9a-f]{40}$")
COMMIT_TAG = re.compile(r"^sha-[0-9a-f]{12}$")
MIX_VERSION = re.compile(r'^\s*version:\s*"([^"]*)"', re.MULTILINE)
API = "https://api.github.com"


class UsageError(Exception):
    pass


def die(code, message):
    print(message, file=sys.stderr)
    sys.exit(code)


# ---------------------------------------------------------------- version ---

def mix_version(text):
    """The single `version: "X.Y.Z"` literal of a mix.exs, or None."""
    found = MIX_VERSION.findall(text)
    if len(found) != 1 or not SEMVER.match(found[0]):
        return None
    return found[0]


# ------------------------------------------------------------------- tags ---

def compute_tags(kind, sha, version=None):
    if not SHA40.match(sha or ""):
        raise UsageError("--sha must be 40 lowercase hex characters")
    commit_tag = "sha-" + sha[:12]
    if kind == "edge":
        return {"immutable": [commit_tag], "moving": "edge"}
    if kind == "version":
        if not SEMVER.match(version or ""):
            raise UsageError("--version must be X.Y.Z for --kind version")
        return {"immutable": [version, commit_tag], "moving": "latest"}
    raise UsageError("--kind must be edge or version")


# -------------------------------------------------------------- retention ---

def parse_time(value):
    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed


def version_tags(version):
    return (version.get("metadata") or {}).get("container", {}).get("tags") or []


def classify(versions, now, max_age_days):
    """Pure. delete <=> tags != [] and every tag is sha-<12hex> and age > max."""
    limit = timedelta(days=max_age_days)
    delete, keep = [], []
    for v in versions:
        tags = version_tags(v)
        if not tags:
            keep.append({"id": v["id"], "reason": "untagged"})
        elif not all(COMMIT_TAG.match(t) for t in tags):
            keep.append({"id": v["id"], "reason": "protected"})
        elif now - parse_time(v["created_at"]) > limit:
            delete.append(v["id"])
        else:
            keep.append({"id": v["id"], "reason": "young"})
    return {"delete": delete, "keep": keep}


def api_request(method, url, token):
    request = urllib.request.Request(
        url,
        method=method,
        headers={
            "Authorization": "Bearer " + token,
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
        },
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        body = response.read()
        return json.loads(body) if body else None


def owner_path(args):
    """Package owner prefix: an organisation (`--org`) or a user account (`--user`)."""
    return f"orgs/{args.org}" if args.org else f"users/{args.user}"


def list_versions(owner, package, token):
    versions, page = [], 1
    while True:
        url = f"{API}/{owner}/packages/container/{package}/versions?per_page=100&page={page}"
        batch = api_request("GET", url, token)
        if not batch:
            return versions
        versions.extend(batch)
        if len(batch) < 100:
            return versions
        page += 1


def retention_api(args):
    token = os.environ.get("GITHUB_TOKEN", "")
    if not token:
        die(1, "GITHUB_TOKEN is not set")
    now = parse_time(args.now) if args.now else datetime.now(timezone.utc)
    lines, failed = [], False
    mode = "apply" if args.apply else "dry run"
    lines.append(f"## Retention ({mode}, older than {args.max_age_days} days, commit-only images)")
    for package in args.package:
        try:
            versions = list_versions(owner_path(args), package, token)
        except (urllib.error.URLError, OSError, ValueError) as error:
            lines.append(f"- {package}: listing failed: {error}")
            failed = True
            break
        result = classify(versions, now, args.max_age_days)
        reasons = {"protected": 0, "young": 0, "untagged": 0}
        for entry in result["keep"]:
            reasons[entry["reason"]] += 1
        deleted = []
        if args.apply:
            for version_id in result["delete"]:
                url = f"{API}/{owner_path(args)}/packages/container/{package}/versions/{version_id}"
                try:
                    api_request("DELETE", url, token)
                except (urllib.error.URLError, OSError) as error:
                    lines.append(f"- {package}: delete of version {version_id} failed: {error}")
                    failed = True
                    break
                deleted.append(version_id)
            if failed:
                lines.append(f"- {package}: deleted before failure: {deleted}")
                break
        lines.append(
            f"- {package}: {'deleted' if args.apply else 'would delete'} "
            f"{len(deleted) if args.apply else len(result['delete'])}, "
            f"protected {reasons['protected']}, young {reasons['young']}, "
            f"untagged {reasons['untagged']}"
        )
        if not args.apply and result["delete"]:
            lines.append(f"  - would delete version ids: {result['delete']}")
    report = "\n".join(lines) + "\n"
    print(report, end="")
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as handle:
            handle.write(report)
    return 1 if failed else 0


# -------------------------------------------------------------------- cli ---

class Parser(argparse.ArgumentParser):
    def error(self, message):  # argparse exits 2 by default; keep it explicit
        die(2, f"{self.prog}: {message}")


def build_parser():
    parser = Parser(prog="registry.py")
    sub = parser.add_subparsers(dest="command", required=True, parser_class=Parser)

    v = sub.add_parser("version")
    v.add_argument("--mix", default="mix.exs")

    t = sub.add_parser("tags")
    t.add_argument("--kind", required=True)
    t.add_argument("--sha", required=True)
    t.add_argument("--version")

    r = sub.add_parser("retention")
    r.add_argument("--versions-json")
    r.add_argument("--now")
    r.add_argument("--max-age-days", type=int, required=True)
    r.add_argument("--org")
    r.add_argument("--user")
    r.add_argument("--package", action="append", default=[])
    r.add_argument("--apply", action="store_true")
    return parser


def main(argv):
    args = build_parser().parse_args(argv)

    if args.command == "version":
        try:
            with open(args.mix, encoding="utf-8") as handle:
                text = handle.read()
        except OSError as error:
            die(1, f"cannot read {args.mix}: {error}")
        found = mix_version(text)
        if found is None:
            die(1, f'{args.mix}: expected exactly one version: "X.Y.Z" literal')
        print(found)
        return 0

    if args.command == "tags":
        try:
            print(json.dumps(compute_tags(args.kind, args.sha, args.version)))
        except UsageError as error:
            die(2, str(error))
        return 0

    if args.max_age_days < 0:
        die(2, "--max-age-days must be >= 0")
    if args.versions_json:
        if not args.now:
            die(2, "--now is required with --versions-json")
        try:
            with open(args.versions_json, encoding="utf-8") as handle:
                versions = json.load(handle)
            now = parse_time(args.now)
        except (OSError, ValueError) as error:
            die(2, f"bad input: {error}")
        print(json.dumps(classify(versions, now, args.max_age_days)))
        return 0
    if args.org and args.user:
        die(2, "retention takes --org or --user, not both")
    if not (args.org or args.user) or not args.package:
        die(2, "retention needs --versions-json, or --org/--user with at least one --package")
    return retention_api(args)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
