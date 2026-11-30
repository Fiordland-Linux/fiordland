#!/usr/bin/env python3
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hashlib
import hmac
import json
import os
import queue
import sys
import threading
import time
import urllib.error
import urllib.request

NAME = os.environ.get("DISCORD_NAME", "GitHub")
AVATAR = os.environ.get("DISCORD_AVATAR", "https://fiordlandlinux.org/assets/github.png")
HOOK = os.environ.get("DISCORD_WEBHOOK", "")
STATE = os.environ.get("STATE_FILE", "/var/lib/fiordland-github-hooks/seen.json")
LISTEN = os.environ.get("HOOK_LISTEN", "127.0.0.1:8471")
OWNER = os.environ.get("HOOK_OWNER", "Fiordland-Linux").lower()
PATH = "/hooks/github"
MAX_BODY = 10 << 20
KEEP = 5000
MAX_COMMITS = 10

COLOURS = {"opened": 0x8EC5FF, "reopened": 0x8EC5FF, "merged": 0xA78BFA, "closed": 0x6B7280,
           "published": 0x34D399, "push": 0x60A5FA, "create": 0x34D399, "delete": 0x6B7280,
           "fork": 0xF59E0B, "star": 0xFBBF24, "unstar": 0x6B7280, "comment": 0x94A3B8,
           "approved": 0x34D399, "changes_requested": 0xF87171, "failed": 0xEF4444,
           "repo": 0x22D3EE, "member": 0xC084FC, "wiki": 0x94A3B8}


def secret():
    value = os.environ.get("GITHUB_HOOK_SECRET", "").strip()
    creds = os.environ.get("CREDENTIALS_DIRECTORY", "")
    path = os.environ.get("GITHUB_HOOK_SECRET_FILE") or (os.path.join(creds, "hook-secret") if creds else "")
    if not value and path:
        try:
            with open(path) as f:
                value = f.read().strip()
        except OSError:
            value = ""
    return value.encode()


def verify(key, body, signature):
    if not key or not signature or not signature.startswith("sha256="):
        return False
    want = "sha256=" + hmac.new(key, body, hashlib.sha256).hexdigest()
    return hmac.compare_digest(want, signature)


class Seen:
    def __init__(self, path):
        self.path = path
        self.lock = threading.Lock()
        try:
            with open(path) as f:
                ids = json.load(f)
            self.ids = [i for i in ids if isinstance(i, str)][-KEEP:]
        except (OSError, ValueError, TypeError):
            self.ids = []
        self.set = set(self.ids)

    def add(self, delivery):
        with self.lock:
            if delivery in self.set:
                return False
            self.ids.append(delivery)
            self.set.add(delivery)
            if len(self.ids) > KEEP:
                for old in self.ids[:-KEEP]:
                    self.set.discard(old)
                self.ids = self.ids[-KEEP:]
            self.save()
            return True

    def save(self):
        d = os.path.dirname(self.path)
        if d:
            os.makedirs(d, exist_ok=True)
        tmp = f"{self.path}.{os.getpid()}.tmp"
        with open(tmp, "w") as f:
            json.dump(self.ids, f)
        os.replace(tmp, self.path)


def line(text, n=90):
    first = (text or "").strip().splitlines()
    return first[0][:n] if first else ""


def body(text, n=400):
    return (text or "").strip()[:n]


def push(repo, p):
    ref = p.get("ref", "")
    if not ref.startswith("refs/heads/") or p.get("deleted"):
        return None
    branch = ref.removeprefix("refs/heads/")
    commits = [c for c in p.get("commits") or [] if c.get("distinct", True)]
    url_base = f"https://github.com/{repo}"
    if not commits:
        if p.get("forced") and not p.get("created"):
            return {"title": f"Force-pushed {branch}"[:256], "url": p.get("compare") or url_base,
                    "color": COLOURS["delete"]}
        return None
    lines = [f"[`{c['id'][:7]}`]({url_base}/commit/{c['id']}) {line(c.get('message'))}"
             for c in commits[-MAX_COMMITS:]]
    if len(commits) > MAX_COMMITS:
        lines.insert(0, f"...and {len(commits) - MAX_COMMITS} earlier")
    n = len(commits)
    url = p.get("compare") if n > 1 and p.get("compare") else f"{url_base}/commit/{commits[-1]['id']}"
    verb = "force-pushed" if p.get("forced") and not p.get("created") else "new"
    return {"title": f"{n} {verb} commit{'s' if n != 1 else ''} to {branch}"[:256], "url": url,
            "description": "\n".join(lines)[:2000], "color": COLOURS["push"]}


def embed(event, p):
    repo = (p.get("repository") or {}).get("full_name", "")
    action = p.get("action", "")
    if event == "push":
        return push(repo, p)
    if event == "pull_request":
        pr = p["pull_request"]
        if action == "closed" and pr.get("merged"):
            action = "merged"
        if action == "ready_for_review":
            action = "opened"
        if action not in ("opened", "reopened", "closed", "merged"):
            return None
        return {"title": f"Pull request #{pr['number']} {action}: {pr.get('title', '')}"[:256],
                "url": pr["html_url"], "description": body(pr.get("body")) if action == "opened" else "",
                "color": COLOURS[action]}
    if event == "pull_request_review" and action == "submitted":
        r, pr = p["review"], p["pull_request"]
        state = (r.get("state") or "").lower()
        if state == "commented" and not (r.get("body") or "").strip():
            return None
        verb = {"approved": "approved", "changes_requested": "requested changes on"}.get(state, "reviewed")
        return {"title": f"{verb.capitalize()} #{pr['number']}: {pr.get('title', '')}"[:256],
                "url": r.get("html_url") or pr["html_url"], "description": body(r.get("body")),
                "color": COLOURS.get(state, COLOURS["comment"])}
    if event == "pull_request_review_comment" and action == "created":
        c, pr = p["comment"], p["pull_request"]
        return {"title": f"Review comment on #{pr['number']}: {pr.get('title', '')}"[:256],
                "url": c["html_url"], "description": body(c.get("body")), "color": COLOURS["comment"]}
    if event == "issues":
        issue = p["issue"]
        if action not in ("opened", "reopened", "closed"):
            return None
        return {"title": f"Issue #{issue['number']} {action}: {issue.get('title', '')}"[:256],
                "url": issue["html_url"], "description": body(issue.get("body")) if action == "opened" else "",
                "color": COLOURS[action]}
    if event == "issue_comment" and action == "created":
        issue, c = p["issue"], p["comment"]
        kind = "pull request" if "pull_request" in issue else "issue"
        return {"title": f"Comment on {kind} #{issue['number']}: {issue.get('title', '')}"[:256],
                "url": c["html_url"], "description": body(c.get("body")), "color": COLOURS["comment"]}
    if event == "commit_comment" and action == "created":
        c = p["comment"]
        return {"title": f"Comment on commit {c.get('commit_id', '')[:7]}"[:256], "url": c["html_url"],
                "description": body(c.get("body")), "color": COLOURS["comment"]}
    if event in ("create", "delete") and p.get("ref_type") in ("branch", "tag"):
        verb = "created" if event == "create" else "deleted"
        ref = p["ref"]
        url = f"https://github.com/{repo}/tree/{ref}" if verb == "created" else f"https://github.com/{repo}"
        return {"title": f"{p['ref_type'].capitalize()} {ref} {verb}"[:256], "url": url,
                "color": COLOURS["create" if verb == "created" else "delete"]}
    if event == "fork":
        f = p["forkee"]
        return {"title": f"Forked to {f['full_name']}"[:256], "url": f["html_url"], "color": COLOURS["fork"]}
    if event == "star" and action in ("created", "deleted"):
        n = (p.get("repository") or {}).get("stargazers_count")
        count = f" ({n} total)" if isinstance(n, int) else ""
        title = f"Starred {repo}{count}" if action == "created" else f"Unstarred {repo}{count}"
        return {"title": title[:256], "url": f"https://github.com/{repo}/stargazers",
                "color": COLOURS["star" if action == "created" else "unstar"]}
    if event == "watch" and action == "started":
        return {"title": f"Starred {repo}", "url": f"https://github.com/{repo}/stargazers", "color": COLOURS["star"]}
    if event == "release" and action == "published":
        rel = p["release"]
        kind = "Pre-release" if rel.get("prerelease") else "Released"
        return {"title": f"{kind} {rel.get('name') or rel['tag_name']}"[:256], "url": rel["html_url"],
                "description": body(rel.get("body")), "color": COLOURS["published"]}
    if event == "public":
        return {"title": f"{repo} is now public", "url": f"https://github.com/{repo}", "color": COLOURS["repo"]}
    if event == "repository" and action in ("created", "deleted", "archived", "unarchived", "renamed",
                                            "publicized", "transferred"):
        return {"title": f"Repository {repo} {action}"[:256], "url": f"https://github.com/{repo}",
                "color": COLOURS["repo"]}
    if event == "member" and action in ("added", "removed"):
        who = (p.get("member") or {}).get("login", "someone")
        verb = "joined" if action == "added" else "left"
        return {"title": f"{who} {verb} {repo}"[:256], "url": f"https://github.com/{who}", "color": COLOURS["member"]}
    if event == "discussion" and action in ("created", "answered"):
        d = p["discussion"]
        verb = "started" if action == "created" else "answered"
        return {"title": f"Discussion #{d['number']} {verb}: {d.get('title', '')}"[:256], "url": d["html_url"],
                "description": body(d.get("body")) if action == "created" else "", "color": COLOURS["opened"]}
    if event == "discussion_comment" and action == "created":
        d, c = p["discussion"], p["comment"]
        return {"title": f"Comment on discussion #{d['number']}: {d.get('title', '')}"[:256], "url": c["html_url"],
                "description": body(c.get("body")), "color": COLOURS["comment"]}
    if event == "workflow_run" and action == "completed":
        run = p["workflow_run"]
        if run.get("conclusion") not in ("failure", "timed_out", "startup_failure"):
            return None
        title = f"{run.get('name', 'Workflow')} failed on {run.get('head_branch', '')}"
        return {"title": title[:256], "url": run["html_url"], "description": line(run.get("display_title"), 200),
                "color": COLOURS["failed"]}
    if event == "gollum":
        pages = p.get("pages") or []
        if not pages:
            return None
        lines = [f"{pg.get('action', 'edited')} [{pg.get('title', '')}]({pg.get('html_url', '')})" for pg in pages[:10]]
        return {"title": f"Wiki updated on {repo}"[:256], "url": f"https://github.com/{repo}/wiki",
                "description": "\n".join(lines)[:2000], "color": COLOURS["wiki"]}
    return None


def message(event, p):
    e = embed(event, p)
    if not e:
        return None
    s = p.get("sender") or {}
    if s.get("login"):
        e["author"] = {"name": s["login"], "icon_url": s.get("avatar_url", ""), "url": f"https://github.com/{s['login']}"}
    repo = (p.get("repository") or {}).get("full_name")
    if repo:
        e["footer"] = {"text": repo}
    e["timestamp"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    if not e.get("description"):
        e.pop("description", None)
    return {"username": NAME, "avatar_url": AVATAR, "embeds": [e], "allowed_mentions": {"parse": []}}


def send(msg, opener=urllib.request.urlopen, sleep=time.sleep):
    data = json.dumps(msg).encode()
    for _ in range(5):
        req = urllib.request.Request(HOOK, data=data, headers={"Content-Type": "application/json",
                                                               "User-Agent": "fiordland-github-hooks"})
        try:
            opener(req, timeout=20).close()
            return True
        except urllib.error.HTTPError as e:
            if e.code == 429 or e.code >= 500:
                try:
                    wait = float(json.loads(e.read() or b"{}").get("retry_after", 2))
                except (ValueError, AttributeError):
                    wait = 2
                sleep(min(max(wait, 0.5), 60))
                continue
            print(f"discord rejected message: {e.code}", file=sys.stderr, flush=True)
            return False
        except (urllib.error.URLError, OSError) as e:
            print(f"discord unreachable: {e}", file=sys.stderr, flush=True)
            sleep(5)
    return False


def worker(q, sender=send):
    while True:
        msg = q.get()
        if msg is None:
            return
        try:
            sender(msg)
        except Exception as e:
            print(f"send failed: {e}", file=sys.stderr, flush=True)


def handle(headers, raw, key, seen, q):
    if not verify(key, raw, headers.get("X-Hub-Signature-256", "")):
        return 401
    event = headers.get("X-GitHub-Event", "")
    delivery = headers.get("X-GitHub-Delivery", "")
    if not event or not delivery or len(delivery) > 64:
        return 400
    try:
        p = json.loads(raw)
    except ValueError:
        return 400
    if not isinstance(p, dict):
        return 400
    owner = ((p.get("repository") or {}).get("owner") or {}).get("login") or (p.get("organization") or {}).get("login", "")
    if owner.lower() != OWNER:
        return 403
    if not seen.add(delivery):
        return 200
    if event == "ping":
        return 200
    try:
        msg = message(event, p)
    except (KeyError, TypeError, AttributeError):
        print(f"could not read {event} {delivery}", file=sys.stderr, flush=True)
        return 202
    if msg:
        try:
            q.put_nowait(msg)
        except queue.Full:
            print(f"queue full, dropped {event} {delivery}", file=sys.stderr, flush=True)
    return 202


def server(key, seen, q):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def reply(self, code):
            self.send_response(code)
            self.send_header("Content-Length", "0")
            self.end_headers()

        def do_POST(self):
            if self.path != PATH:
                return self.reply(404)
            try:
                n = int(self.headers.get("Content-Length", ""))
            except ValueError:
                return self.reply(411)
            if n < 0 or n > MAX_BODY:
                self.close_connection = True
                return self.reply(413)
            raw = self.rfile.read(n)
            self.reply(handle(self.headers, raw, key, seen, q))

        def do_GET(self):
            self.reply(404 if self.path != PATH else 405)

        def log_message(self, fmt, *args):
            pass

    host, port = LISTEN.rsplit(":", 1)
    httpd = ThreadingHTTPServer((host, int(port)), Handler)
    httpd.daemon_threads = True
    return httpd


def main():
    if not HOOK:
        sys.exit("DISCORD_WEBHOOK not set")
    key = secret()
    if len(key) < 20:
        sys.exit("webhook secret missing or too short")
    q = queue.Queue(maxsize=1000)
    threading.Thread(target=worker, args=(q,), daemon=True).start()
    httpd = server(key, Seen(STATE), q)
    print(f"listening on {LISTEN}{PATH}", flush=True)
    httpd.serve_forever()


if __name__ == "__main__":
    main()
