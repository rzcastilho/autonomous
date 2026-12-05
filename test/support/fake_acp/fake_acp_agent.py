#!/usr/bin/env python3
"""Fake ACP agent for hermetic tests (feature 065, contracts/fake-acp-agent.md).

Speaks newline-delimited JSON-RPC on stdio, a subset of the Agent Client Protocol:
initialize, session/new, session/set_config_option, session/prompt, session/cancel,
and agent-side session/update + session/request_permission. Plays the n-th entry of
`sessions` from the JSON file named by AUTONOMOUS_FAKE_ACP_SCENARIO (the last entry
repeats) and records what it received to `<scenario>.received.json`.
"""
import glob
import json
import os
import re
import select
import subprocess
import sys
import time

SCENARIO_PATH = os.environ.get("AUTONOMOUS_FAKE_ACP_SCENARIO")
DEFAULT_SESSION = {"steps": [{"text": "done"}], "stop_reason": "end_turn"}


def load_scenario():
    if not SCENARIO_PATH:
        return {"sessions": [DEFAULT_SESSION]}
    with open(SCENARIO_PATH, encoding="utf-8") as fh:
        return json.load(fh)


def received_path():
    return (SCENARIO_PATH or "fake-acp") + ".received.json"


def read_received():
    try:
        with open(received_path(), encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return []


class Agent:
    def __init__(self):
        scenario = load_scenario()
        self.scenario = scenario
        sessions = scenario.get("sessions") or [DEFAULT_SESSION]
        history = read_received()
        self.index = len(history)
        self.cfg = sessions[min(self.index, len(sessions) - 1)]
        self.record = {
            "argv": sys.argv[1:],
            "env": dict(os.environ),
            "cwd": os.getcwd(),
            "model": None,
            "prompt": None,
            "permission_answers": [],
        }
        self.history = history + [self.record]
        self.save()
        self.buf = b""
        self.eof = False
        self.session_id = "fake-session-%d" % (self.index + 1)
        self.inputs = {}
        self.cancelled = False

    # -- io -------------------------------------------------------------
    def save(self):
        tmp = received_path() + ".tmp"
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(self.history, fh)
        os.replace(tmp, received_path())

    def send(self, obj):
        sys.stdout.write(json.dumps(obj) + "\n")
        sys.stdout.flush()

    def respond(self, rid, result):
        self.send({"jsonrpc": "2.0", "id": rid, "result": result})

    def update(self, upd):
        self.send({"jsonrpc": "2.0", "method": "session/update",
                   "params": {"sessionId": self.session_id, "update": upd}})

    def readline(self, timeout=None):
        """Next JSON message from stdin, None on timeout, raises EOFError at end of input."""
        deadline = None if timeout is None else time.monotonic() + timeout
        while b"\n" not in self.buf:
            if self.eof:
                raise EOFError
            wait = None if deadline is None else max(deadline - time.monotonic(), 0)
            ready, _, _ = select.select([sys.stdin], [], [], wait)
            if not ready:
                return None
            chunk = os.read(sys.stdin.fileno(), 65536)
            if not chunk:
                self.eof = True
                raise EOFError
            self.buf += chunk
        line, self.buf = self.buf.split(b"\n", 1)
        return json.loads(line) if line.strip() else self.readline(timeout)

    def note_cancel(self, msg):
        if msg.get("method") == "session/cancel":
            self.cancelled = True

    def pause(self, seconds):
        """Sleep while still noticing session/cancel."""
        end = time.monotonic() + seconds
        while time.monotonic() < end and not self.cancelled:
            msg = self.readline(min(end - time.monotonic(), 0.05))
            if msg:
                self.note_cancel(msg)

    def apply_rules(self):
        """First rule of the scenario whose `match` is a substring of the prompt overrides
        this session's steps / stop_reason / stderr (prompt-dependent behaviour)."""
        prompt = self.record["prompt"] or ""
        for rule in self.scenario.get("rules") or []:
            if rule.get("match", "") in prompt:
                self.cfg = {**self.cfg, **{k: v for k, v in rule.items() if k != "match"}}
                return

    # -- steps ----------------------------------------------------------
    @staticmethod
    def spec_dir(prompt, cwd):
        """The feature's spec dir: the one the specify prompt pins, else the one the worktree
        branch (`feature/<id>-<slug>`) names, else the dir that holds `attachments/`."""
        pinned = re.search(r"SPECIFY_FEATURE_DIRECTORY=(specs/[A-Za-z0-9_-]+)", prompt)
        if pinned:
            return pinned.group(1)
        try:
            branch = subprocess.run(["git", "rev-parse", "--abbrev-ref", "HEAD"], cwd=cwd,
                                    capture_output=True, text=True, timeout=10).stdout.strip()
            if branch.startswith("feature/"):
                return "specs/" + branch[len("feature/"):]
        except (OSError, subprocess.SubprocessError):
            pass
        att = glob.glob(os.path.join(cwd, "specs/001-*/attachments"))
        return os.path.relpath(os.path.dirname(att[0]), cwd) if len(att) == 1 else "specs/001-fake"

    def phase_artifacts(self):
        """What a real Spec Kit phase leaves in the worktree (the artifact gates read the
        tree, not the transcript): spec/plan/tasks under specs/NNN-*, and a source file for
        implement. Chosen from the prompt's slash command."""
        prompt = self.record["prompt"] or ""
        cwd = os.getcwd()
        spec_dir = self.spec_dir(prompt, cwd)
        files = {
            "/speckit-specify": (spec_dir + "/spec.md", "# Spec\n\nFake feature spec.\n"),
            "/speckit-plan": (spec_dir + "/plan.md", "# Plan\n\nFake implementation plan.\n"),
            "/speckit-tasks": (spec_dir + "/tasks.md", "# Tasks\n\n- [ ] T001 Do the thing\n"),
            # one file per feature: in a stacked worktree an earlier feature's file is already there
            "/speckit-implement": ("lib/fake_feature_%s.ex" % os.path.basename(spec_dir).replace("-", "_"),
                                   "defmodule FakeFeature do\nend\n"),
        }
        for marker, (rel, body) in files.items():
            # the invocation is the harness's own: `/speckit-plan` (claude), `$speckit-plan` (stub)
            if marker in prompt or ("$" + marker[1:]) in prompt:
                path = os.path.join(cwd, rel)
                os.makedirs(os.path.dirname(path), exist_ok=True)
                with open(path, "w", encoding="utf-8") as fh:
                    fh.write(body)
                return

    def check_off(self, mode):
        """Tick tasks in `<spec dir>/tasks.md` (default `specs/001-fake`) and drop a source file
        outside specs/ (the implement artifact gate wants a real change).
        mode "scoped": the task `T00<n> ` of the prompt's `Implement ONLY the tasks in "Phase <n>:`
        (source file lib/fake_phase_<n>.ex); "scoped_tick_only": same without the source file;
        "first": the first unchecked task (source file lib/fake_progress_<k>.ex)."""
        prompt = self.record["prompt"] or ""
        cwd = os.getcwd()
        path = os.path.join(cwd, "specs/001-fake/tasks.md")
        if not os.path.exists(path):
            # a worktree on `feature/<id>-<slug>` keeps its tasks in that spec dir
            path = os.path.join(cwd, self.spec_dir(prompt, cwd), "tasks.md")
        if not os.path.exists(path):
            return
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().split("\n")
        n = None
        if mode in ("scoped", "scoped_tick_only"):
            m = re.search(r'Implement ONLY the tasks in "Phase (\d+):', prompt)
            if not m:
                return
            n = m.group(1)
            lines = [l.replace("[ ]", "[X]") if ("T00%s " % n) in l else l for l in lines]
        else:
            for i, l in enumerate(lines):
                if "- [ ]" in l:
                    lines[i] = l.replace("[ ]", "[X]", 1)
                    n = "p%d" % i
                    break
            else:
                return
        with open(path, "w", encoding="utf-8") as fh:
            fh.write("\n".join(lines))
        if mode != "scoped_tick_only":
            impl = os.path.join(cwd, "lib/fake_phase_%s.ex" % n)
            os.makedirs(os.path.dirname(impl), exist_ok=True)
            with open(impl, "w", encoding="utf-8") as fh:
                fh.write("defmodule FakePhase%s do\nend\n" % n)

    def tool_meta(self, name):
        if self.cfg.get("meta") is False:
            return {}
        return {"_meta": {"claudeCode": {"toolName": name}}}

    def run_step(self, step):
        if "text" in step:
            self.update({"sessionUpdate": "agent_message_chunk",
                         "content": {"type": "text", "text": step["text"]}})
        elif "thought" in step:
            self.update({"sessionUpdate": "agent_thought_chunk",
                         "content": {"type": "text", "text": step["thought"]}})
        elif "tool_call" in step:
            tc = step["tool_call"]
            self.inputs[tc["id"]] = tc.get("input", {})
            base = {"toolCallId": tc["id"], "kind": tc.get("kind", "other"),
                    "status": "pending", **self.tool_meta(tc["name"])}
            # observed shape: the call arrives with empty rawInput, the update carries it
            self.update({"sessionUpdate": "tool_call", "title": "Terminal",
                         "rawInput": {}, **base})
            self.update({"sessionUpdate": "tool_call_update", "title": tc["name"],
                         "rawInput": self.inputs[tc["id"]], **{**base, "status": "in_progress"}})
        elif "permission" in step:
            self.permission(step["permission"])
        elif "tool_result" in step:
            tr = step["tool_result"]
            out = tr.get("output", "")
            self.update({"sessionUpdate": "tool_call_update", "toolCallId": tr["id"],
                         "status": tr.get("status", "completed"),
                         "rawInput": self.inputs.get(tr["id"], {}),
                         "rawOutput": out,
                         "content": [{"type": "content",
                                      "content": {"type": "text", "text": "```\n%s\n```" % out}}]})
        elif "usage" in step:
            usage = dict(step["usage"])
            cost = usage.pop("cost", None)
            upd = {"sessionUpdate": "usage_update", "used": 0, "size": 1000000, **usage}
            if cost is not None:
                upd["cost"] = cost if isinstance(cost, dict) else {"amount": cost, "currency": "USD"}
            self.update(upd)
        elif "write_file" in step:
            wf = step["write_file"]
            path = wf["path"]
            os.makedirs(os.path.dirname(os.path.join(os.getcwd(), path)) or ".", exist_ok=True)
            with open(os.path.join(os.getcwd(), path), "w", encoding="utf-8") as fh:
                fh.write(wf.get("content", ""))
        elif "append_file" in step:
            af = step["append_file"]
            path = os.path.join(os.getcwd(), af["path"])
            os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
            with open(path, "a", encoding="utf-8") as fh:
                fh.write(af.get("content", ""))
        elif "shell" in step:
            # argv list run in the session cwd (e.g. ["git", "checkout", "-b", "other"])
            subprocess.run(step["shell"], cwd=os.getcwd(), capture_output=True, timeout=30)
        elif "check_off" in step:
            self.check_off(step["check_off"])
        elif "phase_artifacts" in step:
            self.phase_artifacts()
        elif "sleep_ms" in step:
            self.pause(step["sleep_ms"] / 1000.0)

    def permission(self, p):
        rid = "perm-%s" % p["id"]
        # observed shape: the request carries kind and title only, no _meta / tool name
        self.send({"jsonrpc": "2.0", "id": rid, "method": "session/request_permission",
                   "params": {"sessionId": self.session_id,
                              "toolCall": {"toolCallId": p["id"], "title": p["name"],
                                           "kind": p.get("kind", "other"), "status": "pending"},
                              "options": [
                                  {"optionId": "allow", "name": "Allow", "kind": "allow_once"},
                                  {"optionId": "reject", "name": "Reject", "kind": "reject_once"}]}})
        while True:
            msg = self.readline()
            if msg.get("id") == rid and "method" not in msg:
                outcome = (msg.get("result") or {}).get("outcome") or {}
                self.record["permission_answers"].append(
                    {"id": p["id"], "outcome": outcome.get("optionId") or outcome.get("outcome")})
                self.save()
                return
            self.note_cancel(msg)

    def prompt(self, rid, params):
        blocks = params.get("prompt") or []
        self.record["prompt"] = "\n".join(b.get("text", "") for b in blocks if b.get("type") == "text")
        self.save()
        lines = self.cfg.get("stderr") or []
        for line in lines:
            sys.stderr.write(line + "\n")
            sys.stderr.flush()
        if lines:
            # stdout and stderr are separate pipes with no ordering guarantee between them;
            # let the host read the stderr lines before the turn can end
            time.sleep(0.1)
        self.apply_rules()
        steps = self.cfg.get("steps") or []
        limit = self.cfg.get("exit_after_steps")
        for n, step in enumerate(steps):
            if limit is not None and n >= limit:
                os._exit(1)
            if self.cancelled:
                break
            self.run_step(step)
        if limit is not None and len(steps) >= limit:
            os._exit(1)
        if self.cfg.get("frame_bytes"):
            self.update({"sessionUpdate": "agent_message_chunk",
                         "content": {"type": "text", "text": "x" * int(self.cfg["frame_bytes"])}})
        if self.cfg.get("stall"):
            while not self.cancelled:
                msg = self.readline()
                self.note_cancel(msg)
        if self.cfg.get("prompt_error"):
            # a failed turn: the model call failed, the agent process stays up
            self.send({"jsonrpc": "2.0", "id": rid,
                       "error": {"code": -32603, "message": self.cfg["prompt_error"]}})
            return
        stop = "cancelled" if self.cancelled else self.cfg.get("stop_reason", "end_turn")
        self.respond(rid, {"stopReason": stop})

    # -- main loop ------------------------------------------------------
    def serve(self):
        if self.cfg.get("exit_before_init"):
            for line in self.cfg.get("stderr") or []:
                sys.stderr.write(line + "\n")
            sys.stderr.flush()
            sys.exit(1)
        while True:
            try:
                msg = self.readline()
            except EOFError:
                return
            method, rid = msg.get("method"), msg.get("id")
            params = msg.get("params") or {}
            if method == "initialize":
                self.respond(rid, {"protocolVersion": 1,
                                   "agentInfo": {"name": "fake-acp-agent", "version": "1.0.0"},
                                   "agentCapabilities": {"loadSession": False},
                                   "authMethods": []})
            elif method == "session/new":
                self.respond(rid, {"sessionId": self.session_id})
            elif method == "session/set_config_option":
                if params.get("configId") == "model":
                    self.record["model"] = params.get("value")
                    self.save()
                self.respond(rid, {"configOptions": []})
            elif method == "session/set_model":
                self.record["model"] = params.get("modelId")
                self.save()
                self.respond(rid, {})
            elif method == "session/prompt":
                self.prompt(rid, params)
            elif method == "session/cancel":
                self.cancelled = True
            elif rid is not None and method is not None:
                self.send({"jsonrpc": "2.0", "id": rid,
                           "error": {"code": -32601, "message": "method not found: %s" % method}})


if __name__ == "__main__":
    Agent().serve()
