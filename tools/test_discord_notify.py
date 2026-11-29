import time
import runpy
from datetime import datetime, timezone
from pathlib import Path
from unittest.mock import patch

import pytest


def test_retry_after_partial_delivery(tmp_path):
    notify = runpy.run_path(str(Path(__file__).with_name("discord-notify.py")))
    poll = notify["poll"]
    stamp = datetime.now(timezone.utc).isoformat()
    events = [{"id": str(i), "actor": {}, "type": "IssuesEvent", "created_at": stamp} for i in (1, 2, 3, 4)]
    delivered = []

    def send(repo, event, actor):
        if event["id"] == "4" and delivered == ["2"]:
            raise OSError("delivery failed")
        delivered.append(event["id"])

    state = {"repos": {"repo": {"seen": ["1"], "etag": "previous"}}}
    with patch.dict(poll.__globals__, STATE=str(tmp_path / "state.json"),
                    fetch=lambda *_: (events, "next"), embed=lambda _, e: e if e["id"] != "3" else None, post=send):
        with pytest.raises(OSError):
            poll("repo", state)
        saved = notify["load"]()
        assert saved["repos"]["repo"] == {"seen": ["1", "2", "3"], "etag": "previous", "pushes": []}
        with patch.dict(poll.__globals__, post=lambda _, e, actor: delivered.append(e["id"])):
            poll("repo", saved)
            poll("first-poll", saved)
    assert delivered == ["2", "4"]


def test_late_events_and_repeated_push_ids(tmp_path):
    poll = runpy.run_path(str(Path(__file__).with_name("discord-notify.py")))["poll"]
    now = datetime.now(timezone.utc).isoformat()
    old = "2020-01-01T00:00:00Z"

    def event(i, stamp, kind, payload):
        return {"id": str(i), "created_at": stamp, "type": kind, "payload": payload, "actor": {}}

    events = [event(1, now, "PushEvent", {"push_id": 42}),
              event(2, now, "PushEvent", {"push_id": 42}),
              event(3, old, "PushEvent", {"push_id": 43}),
              event(4, old, "CreateEvent", {"ref": "release"}),
              event(5, now, "PushEvent", {"push_id": 44, "head": "previously-authored-commit"}),
              event(6, now, "PullRequestEvent", {"action": "opened"})]
    state = {"repos": {"repo": {"seen": ["1"]}}}
    posted = []
    with patch.dict(poll.__globals__, STATE=str(tmp_path / "state.json"), fetch=lambda *_: (events, "v1"),
                    embed=lambda _, e: {"id": e["id"]}, post=lambda _, e, actor: posted.append(e)):
        poll("repo", state)
        poll("repo", state)
        # GitHub can return a push under a different event ID on a later page.
        events[:] = [event(7, now, "PushEvent", {"push_id": 44})]
        poll("repo", state)
    assert [e["id"] for e in posted] == ["5", "6"]
    assert all(e["timestamp"] == now for e in posted)
    assert state["repos"]["repo"]["seen"] == [str(i) for i in range(1, 8)]


import io
import json
import urllib.error


def load_notify(tmp_path, **extra):
    g = runpy.run_path(str(Path(__file__).with_name("discord-notify.py")))["main"].__globals__
    g.update(STATE=str(tmp_path / "state.json"), HOOK="https://discord.test/hook", REPOS=["a/one", "a/two"], **extra)
    return g


class Net:
    def __init__(self, now, events=None, interval=None):
        self.now = now
        self.events = events if events is not None else {}
        self.calls = []
        self.posts = []
        self.interval = interval
        self.rules = []

    def __call__(self, request, timeout=None):
        url = request.full_url
        self.calls.append((url, dict(request.header_items())))
        if url.startswith("https://discord.test"):
            self.posts.append(json.loads(request.data))
            return Resp({}, b"")
        for matcher, answer in self.rules:
            if matcher(url):
                return answer(url)
        repo = url.split("/repos/")[1].rsplit("/events", 1)[0]
        headers = {"ETag": "e1"}
        if self.interval:
            headers["X-Poll-Interval"] = str(self.interval)
        return Resp(headers, json.dumps(self.events.get(repo, [])).encode())


class Resp:
    def __init__(self, headers, body):
        self.headers = headers
        self.body = body

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def read(self, *args):
        return self.body

    def close(self):
        pass


def failure(url, code, **headers):
    raise urllib.error.HTTPError(url, code, "limited", headers, io.BytesIO(b"{}"))


def issue(i, when):
    return {"id": str(i), "type": "IssuesEvent", "created_at": when,
            "actor": {"login": "u", "avatar_url": "x"},
            "payload": {"action": "opened", "issue": {"number": i, "title": f"t{i}", "html_url": f"https://github.com/a/{i}"}}}


def run_main(notify, net, now):
    with patch("urllib.request.urlopen", net), patch("time.time", lambda: now):
        try:
            notify["main"]()
        except SystemExit as exit:
            return exit.code
    return 0


def iso(now):
    return datetime.fromtimestamp(now, timezone.utc).isoformat()


def test_crash_between_events_replays_nothing_delivered(tmp_path):
    notify = load_notify(tmp_path)
    now = time.time()
    events = [issue(i, iso(now)) for i in (1, 2, 3, 4)]
    state = {"repos": {"a/one": {"seen": ["0"]}}}
    delivered = []

    def send(repo, event, actor):
        if len(delivered) == 2:
            raise KeyboardInterrupt
        delivered.append(event["title"])

    with patch.dict(notify["poll"].__globals__, fetch=lambda *_: (events, "e"), post=send):
        with pytest.raises(KeyboardInterrupt):
            notify["poll"]("a/one", state)
        on_disk = json.loads(Path(notify["STATE"]).read_text())
        assert on_disk["repos"]["a/one"]["seen"] == ["0", "1", "2"]
        assert not list(tmp_path.glob("*.tmp"))
        again = []
        with patch.dict(notify["poll"].__globals__, post=lambda r, e, a: again.append(e["title"])):
            notify["poll"]("a/one", notify["load"]())
    assert len(delivered) == 2 and len(again) == 2
    assert not set(delivered) & set(again)


def test_rate_limit_pauses_until_reset_and_resumes_same_repo(tmp_path):
    notify = load_notify(tmp_path)
    now = 1_800_000_000
    net = Net(now, {"a/two": [issue(9, iso(now))]})
    net.rules.append((lambda u: "a/one" in u, lambda u: failure(u, 403, **{"X-RateLimit-Remaining": "0", "X-RateLimit-Reset": str(now + 900)})))
    assert run_main(notify, net, now) == 0
    saved = json.loads(Path(notify["STATE"]).read_text())
    assert saved["github_retry_at"] == now + 900
    assert saved["resume"] == "a/one"
    assert len(net.calls) == 1

    net.calls.clear()
    assert run_main(notify, net, now + 300) == 0
    assert net.calls == []

    net.rules.clear()
    assert run_main(notify, net, now + 901) == 0
    assert [u.split("/repos/")[1].split("/events")[0] for u, _ in net.calls] == ["a/one", "a/two"]
    assert "github_retry_at" not in json.loads(Path(notify["STATE"]).read_text())


def test_retry_after_and_secondary_limits(tmp_path):
    notify = load_notify(tmp_path)
    now = 1_800_000_000
    net = Net(now)
    net.rules.append((lambda u: True, lambda u: failure(u, 403, **{"Retry-After": "120"})))
    run_main(notify, net, now)
    assert json.loads(Path(notify["STATE"]).read_text())["github_retry_at"] == now + 120
    net2 = Net(now)
    net2.rules.append((lambda u: True, lambda u: failure(u, 429)))
    (tmp_path / "state.json").unlink()
    run_main(notify, net2, now)
    assert json.loads(Path(notify["STATE"]).read_text())["github_retry_at"] == now + 60
    other = Net(now)
    other.rules.append((lambda u: True, lambda u: failure(u, 500)))
    (tmp_path / "state.json").unlink()
    assert run_main(notify, other, now) == 1
    assert "github_retry_at" not in json.loads(Path(notify["STATE"]).read_text())


def test_rate_limit_inside_event_lookup_keeps_event_unseen(tmp_path):
    notify = load_notify(tmp_path)
    now = 1_800_000_000
    push = {"id": "5", "type": "PushEvent", "created_at": iso(now), "actor": {"login": "u", "avatar_url": "x"},
            "payload": {"push_id": 7, "ref": "refs/heads/main", "head": "b" * 40, "before": "a" * 40}}
    net = Net(now, {"a/one": [issue(4, iso(now)), push]})
    net.rules.append((lambda u: "/compare/" in u, lambda u: failure(u, 403, **{"X-RateLimit-Remaining": "0", "X-RateLimit-Reset": str(now + 600)})))
    Path(notify["STATE"]).write_text(json.dumps({"repos": {"a/one": {"seen": ["1"]}}}))
    run_main(notify, net, now)
    saved = json.loads(Path(notify["STATE"]).read_text())
    assert saved["repos"]["a/one"]["seen"] == ["1", "4"]
    assert saved["github_retry_at"] == now + 600
    assert len(net.posts) == 1
    assert "4" in net.posts[0]["embeds"][0]["title"]


def test_exhausted_budget_stops_further_requests(tmp_path):
    notify = load_notify(tmp_path)
    now = 1_800_000_000
    net = Net(now)
    net.rules.append((lambda u: True, lambda u: Resp({"ETag": "e", "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": str(now + 1200)}, b"[]")))
    Path(notify["STATE"]).write_text(json.dumps({"repos": {"a/one": {"seen": ["1"]}, "a/two": {"seen": ["1"]}}}))
    run_main(notify, net, now)
    assert len(net.calls) == 1
    assert json.loads(Path(notify["STATE"]).read_text())["github_retry_at"] == now + 1200


def test_poll_interval_is_honoured(tmp_path):
    notify = load_notify(tmp_path)
    now = 1_800_000_000
    net = Net(now, interval=120)
    run_main(notify, net, now)
    assert len(net.calls) == 2
    net.calls.clear()
    run_main(notify, net, now + 60)
    assert net.calls == []
    run_main(notify, net, now + 130)
    assert len(net.calls) == 2


def test_token_from_env_or_file_is_sent_but_never_logged_or_saved(tmp_path, monkeypatch, capsys):
    secret = "ghp_example_secret_value"
    now = 1_800_000_000
    monkeypatch.delenv("FIORD_GITHUB_TOKEN", raising=False)
    monkeypatch.delenv("FIORD_GITHUB_TOKEN_FILE", raising=False)
    anonymous = Net(now)
    run_main(load_notify(tmp_path), anonymous, now)
    assert all("Authorization" not in headers for _, headers in anonymous.calls)

    token_file = tmp_path / "token"
    token_file.write_text(f"  {secret}\n")
    monkeypatch.setenv("FIORD_GITHUB_TOKEN_FILE", str(token_file))
    (tmp_path / "state.json").unlink()
    from_file = Net(now)
    from_file.rules.append((lambda u: "a/two" in u, lambda u: failure(u, 500)))
    assert run_main(load_notify(tmp_path), from_file, now) == 1
    api_calls = [headers for url, headers in from_file.calls if "api.github.com" in url]
    assert api_calls and all(h.get("Authorization") == f"Bearer {secret}" for h in api_calls)
    assert all(not url.startswith("https://discord") or "Authorization" not in h for url, h in from_file.calls)

    monkeypatch.setenv("FIORD_GITHUB_TOKEN", "ghp_env_wins")
    monkeypatch.setenv("FIORD_GITHUB_TOKEN_FILE", str(tmp_path / "missing"))
    (tmp_path / "state.json").unlink()
    from_env = Net(now)
    run_main(load_notify(tmp_path), from_env, now)
    assert all(h.get("Authorization") == "Bearer ghp_env_wins" for u, h in from_env.calls)

    captured = capsys.readouterr()
    assert secret not in captured.out + captured.err
    assert "ghp_env_wins" not in captured.out + captured.err
    assert secret not in (tmp_path / "state.json").read_text()
