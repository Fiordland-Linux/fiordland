import hashlib
import hmac
import io
import json
import queue
import runpy
import threading
import urllib.error
import urllib.request
from pathlib import Path

import pytest

KEY = b"k" * 32


@pytest.fixture
def hooks(tmp_path):
    g = runpy.run_path(str(Path(__file__).with_name("github-hooks.py")))["main"].__globals__
    g.update(HOOK="https://discord.test/hook")
    return g


def sign(raw, key=KEY):
    return "sha256=" + hmac.new(key, raw, hashlib.sha256).hexdigest()


def repo(name="fiordland"):
    return {"full_name": f"Fiordland-Linux/{name}", "owner": {"login": "Fiordland-Linux"}, "stargazers_count": 7}


def deliver(h, tmp_path, event, payload, delivery="d1", key=KEY, seen=None, q=None):
    raw = json.dumps(payload).encode()
    headers = {"X-Hub-Signature-256": sign(raw, key), "X-GitHub-Event": event, "X-GitHub-Delivery": delivery}
    seen = seen or h["Seen"](str(tmp_path / "seen.json"))
    q = q if q is not None else queue.Queue()
    return h["handle"](headers, raw, KEY, seen, q), q


def test_signatures(hooks):
    raw = b'{"a":1}'
    assert hooks["verify"](KEY, raw, sign(raw))
    assert not hooks["verify"](KEY, raw, sign(raw, b"x" * 32))
    assert not hooks["verify"](KEY, raw + b" ", sign(raw))
    assert not hooks["verify"](KEY, raw, "")
    assert not hooks["verify"](KEY, raw, sign(raw).replace("sha256=", "sha1="))
    assert not hooks["verify"](b"", raw, sign(raw, b""))


def test_rejects_bad_requests(hooks, tmp_path):
    p = {"repository": repo(), "sender": {"login": "a"}}
    assert deliver(hooks, tmp_path, "star", p, key=b"y" * 32)[0] == 401
    assert deliver(hooks, tmp_path, "", p)[0] == 400
    other = {"repository": {"full_name": "evil/x", "owner": {"login": "evil"}}}
    assert deliver(hooks, tmp_path, "star", other)[0] == 403
    raw = b"not json"
    headers = {"X-Hub-Signature-256": sign(raw), "X-GitHub-Event": "push", "X-GitHub-Delivery": "z"}
    assert hooks["handle"](headers, raw, KEY, hooks["Seen"](str(tmp_path / "s2.json")), queue.Queue()) == 400


def test_redeliveries_post_once_and_survive_restarts(hooks, tmp_path):
    p = {"action": "created", "repository": repo(), "sender": {"login": "kea", "avatar_url": "x"}}
    path = str(tmp_path / "seen.json")
    q = queue.Queue()
    assert deliver(hooks, tmp_path, "star", p, "abc", seen=hooks["Seen"](path), q=q)[0] == 202
    assert deliver(hooks, tmp_path, "star", p, "abc", seen=hooks["Seen"](path), q=q)[0] == 200
    assert deliver(hooks, tmp_path, "ping", p, "ping1", seen=hooks["Seen"](path), q=q)[0] == 200
    assert q.qsize() == 1
    e = q.get()["embeds"][0]
    assert e["title"] == "Starred Fiordland-Linux/fiordland (7 total)"
    assert e["author"]["name"] == "kea"
    assert e["footer"]["text"] == "Fiordland-Linux/fiordland"


def test_seen_is_bounded(hooks, tmp_path):
    hooks["KEEP"] = 3
    s = hooks["Seen"](str(tmp_path / "seen.json"))
    for i in range(5):
        assert s.add(str(i))
    assert s.ids == ["2", "3", "4"]
    assert s.add("0")
    assert not s.add("4")
    assert json.loads((tmp_path / "seen.json").read_text())[-1] == "0"


def commit(i, distinct=True, msg=None):
    return {"id": f"{i:040x}", "message": msg or f"change {i}\n\nbody", "distinct": distinct}


def test_push_lists_only_new_commits(hooks):
    p = {"ref": "refs/heads/main", "repository": repo(), "compare": "https://github.com/c",
         "commits": [commit(1, False), commit(2, False), commit(3)]}
    e = hooks["embed"]("push", p)
    assert e["title"] == "1 new commit to main"
    assert "change 3" in e["description"] and "change 1" not in e["description"]
    assert e["url"].endswith("/commit/" + f"{3:040x}")
    p["commits"] = [commit(1, False), commit(2, False)]
    assert hooks["embed"]("push", p) is None
    p["commits"] = [commit(i) for i in range(15)]
    e = hooks["embed"]("push", p)
    assert e["title"] == "15 new commits to main" and e["url"] == "https://github.com/c"
    assert e["description"].startswith("...and 5 earlier")
    assert hooks["embed"]("push", {**p, "ref": "refs/tags/v1"}) is None
    assert hooks["embed"]("push", {**p, "deleted": True, "commits": []}) is None
    forced = hooks["embed"]("push", {**p, "forced": True, "commits": []})
    assert forced["title"] == "Force-pushed main"


def test_event_kinds(hooks):
    r = repo()
    pr = {"number": 5, "title": "t", "html_url": "u", "body": "b", "merged": True}
    e = hooks["embed"]
    assert e("pull_request", {"action": "closed", "pull_request": pr, "repository": r})["title"] == "Pull request #5 merged: t"
    assert e("pull_request", {"action": "synchronize", "pull_request": pr, "repository": r}) is None
    assert e("pull_request", {"action": "opened", "pull_request": pr, "repository": r})["description"] == "b"
    rv = {"state": "approved", "html_url": "r", "body": ""}
    assert e("pull_request_review", {"action": "submitted", "review": rv, "pull_request": pr})["title"].startswith("Approved #5")
    assert e("pull_request_review", {"action": "submitted", "review": {**rv, "state": "commented"}, "pull_request": pr}) is None
    issue = {"number": 9, "title": "bug", "html_url": "i", "body": "x"}
    assert e("issues", {"action": "opened", "issue": issue, "repository": r})["title"] == "Issue #9 opened: bug"
    assert e("issues", {"action": "labeled", "issue": issue, "repository": r}) is None
    c = {"html_url": "c", "body": "hi"}
    assert e("issue_comment", {"action": "created", "issue": {**issue, "pull_request": {}}, "comment": c})["title"].startswith("Comment on pull request #9")
    assert e("issue_comment", {"action": "edited", "issue": issue, "comment": c}) is None
    assert e("create", {"ref_type": "tag", "ref": "v1", "repository": r})["title"] == "Tag v1 created"
    assert e("delete", {"ref_type": "branch", "ref": "x", "repository": r})["title"] == "Branch x deleted"
    assert e("fork", {"forkee": {"full_name": "a/b", "html_url": "f"}, "repository": r})["title"] == "Forked to a/b"
    assert e("star", {"action": "deleted", "repository": r})["title"].startswith("Unstarred")
    rel = {"name": "", "tag_name": "v2", "html_url": "h", "body": "notes", "prerelease": True}
    assert e("release", {"action": "published", "release": rel, "repository": r})["title"] == "Pre-release v2"
    assert e("release", {"action": "created", "release": rel, "repository": r}) is None
    assert e("member", {"action": "added", "member": {"login": "kaka"}, "repository": r})["title"] == "kaka joined Fiordland-Linux/fiordland"
    assert e("repository", {"action": "archived", "repository": r})["title"].endswith("archived")
    run = {"name": "ci", "head_branch": "main", "html_url": "w", "conclusion": "failure", "display_title": "x"}
    assert e("workflow_run", {"action": "completed", "workflow_run": run, "repository": r})["title"] == "ci failed on main"
    assert e("workflow_run", {"action": "completed", "workflow_run": {**run, "conclusion": "success"}, "repository": r}) is None
    d = {"number": 3, "title": "q", "html_url": "d", "body": "?"}
    assert e("discussion", {"action": "created", "discussion": d, "repository": r})["title"] == "Discussion #3 started: q"
    assert e("gollum", {"pages": [{"action": "edited", "title": "Home", "html_url": "w"}], "repository": r})
    assert e("check_run", {"action": "completed", "repository": r}) is None


def test_malformed_payload_is_accepted_but_not_posted(hooks, tmp_path):
    code, q = deliver(hooks, tmp_path, "pull_request", {"action": "opened", "repository": repo()})
    assert code == 202 and q.empty()


def test_mentions_are_never_parsed(hooks):
    msg = hooks["message"]("issues", {"action": "opened", "repository": repo(),
                                      "issue": {"number": 1, "title": "@everyone", "html_url": "u", "body": "@here"}})
    assert msg["allowed_mentions"] == {"parse": []}


class Resp:
    def close(self):
        pass


def test_send_retries_rate_limits(hooks):
    calls, waits = [], []

    def opener(req, timeout):
        calls.append(req)
        if len(calls) < 3:
            raise urllib.error.HTTPError(req.full_url, 429, "slow", {}, io.BytesIO(b'{"retry_after": 1.5}'))
        return Resp()

    assert hooks["send"]({"x": 1}, opener=opener, sleep=waits.append)
    assert waits == [1.5, 1.5] and len(calls) == 3

    def bad(req, timeout):
        raise urllib.error.HTTPError(req.full_url, 400, "bad", {}, io.BytesIO(b""))

    assert not hooks["send"]({"x": 1}, opener=bad, sleep=waits.append)


def test_server_end_to_end(hooks, tmp_path):
    hooks["LISTEN"] = "127.0.0.1:0"
    q = queue.Queue()
    httpd = hooks["server"](KEY, hooks["Seen"](str(tmp_path / "seen.json")), q)
    port = httpd.server_address[1]
    t = threading.Thread(target=httpd.serve_forever, daemon=True)
    t.start()
    try:
        raw = json.dumps({"action": "created", "repository": repo()}).encode()

        def post(path, sig):
            req = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=raw, method="POST", headers={
                "X-Hub-Signature-256": sig, "X-GitHub-Event": "star", "X-GitHub-Delivery": "e2e",
                "Content-Type": "application/json"})
            try:
                with urllib.request.urlopen(req, timeout=5) as r:
                    return r.status
            except urllib.error.HTTPError as err:
                return err.code

        assert post("/nope", sign(raw)) == 404
        assert post("/hooks/github", "sha256=00") == 401
        assert post("/hooks/github", sign(raw)) == 202
        assert post("/hooks/github", sign(raw)) == 200
        assert q.qsize() == 1
    finally:
        httpd.shutdown()
        httpd.server_close()
