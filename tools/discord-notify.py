#!/usr/bin/env python3
from datetime import datetime
import json
import os
import sys
import time
import urllib.error
import urllib.request

REPOS = [r.strip() for r in os.environ.get("FIORD_REPOS", "Fiordland-Linux/fiordland,Fiordland-Linux/tawaki,Fiordland-Linux/rawaru,Fiordland-Linux/kuaka").split(",") if r.strip()]
NAME = os.environ.get("DISCORD_NAME", "GitHub")
AVATAR = os.environ.get("DISCORD_AVATAR", "https://fiordlandlinux.org/assets/github.png")
HOOK = os.environ.get("DISCORD_WEBHOOK", "")
STATE = os.environ.get("STATE_FILE", "/var/lib/fiordland-discord/state.json")

MAX_EVENT_AGE = 3600
DEFAULT_PAUSE = 60
LOW_WATER = 1
RATE = {"remaining": None, "reset": 0, "interval": 60}

COLOURS = {"opened": 0x8EC5FF, "reopened": 0x8EC5FF, "merged": 0xA78BFA, "closed": 0x6B7280, "published": 0x34D399,
           "push": 0x60A5FA, "create": 0x34D399, "delete": 0x6B7280, "fork": 0xF59E0B, "star": 0xFBBF24}


def load():
    try:
        with open(STATE) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def save(state):
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    tmp = f"{STATE}.{os.getpid()}.tmp"
    with open(tmp, "w") as f:
        json.dump(state, f)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, STATE)


class RateLimited(Exception):
    def __init__(self, until):
        super().__init__(f"GitHub rate limit until {until}")
        self.until = until


def token():
    value = os.environ.get("FIORD_GITHUB_TOKEN", "").strip()
    path = os.environ.get("FIORD_GITHUB_TOKEN_FILE", "")
    if not value and path:
        try:
            with open(path) as f:
                value = f.read().strip()
        except OSError:
            value = ""
    return value


def api(repo, path):
    request = urllib.request.Request(f"https://api.github.com/repos/{repo}/{path}",
                                  headers={"User-Agent": "fiordland-discord", "Accept": "application/vnd.github+json"})
    if value := token():
        request.add_header("Authorization", f"Bearer {value}")
    return request


def whole(value):
    return int(value) if value is not None and value.strip().isdigit() else None


def note(headers):
    remaining, reset, interval = (whole(headers.get(k)) for k in ("X-RateLimit-Remaining", "X-RateLimit-Reset", "X-Poll-Interval"))
    if remaining is not None:
        RATE["remaining"] = remaining
    if reset is not None:
        RATE["reset"] = reset
    if interval is not None:
        RATE["interval"] = interval


def resume_at(headers):
    now = int(time.time())
    retry, reset = whole(headers.get("Retry-After")), whole(headers.get("X-RateLimit-Reset"))
    return max(now + (retry if retry is not None else DEFAULT_PAUSE), reset or 0)


def limited(e):
    if e.code == 429:
        return True
    return e.code == 403 and (e.headers.get("X-RateLimit-Remaining") == "0" or "Retry-After" in e.headers)


def gh_open(request):
    if RATE["remaining"] is not None and RATE["remaining"] <= LOW_WATER and RATE["reset"] > time.time():
        raise RateLimited(RATE["reset"])
    try:
        response = urllib.request.urlopen(request, timeout=20)
    except urllib.error.HTTPError as e:
        note(e.headers)
        if limited(e):
            raise RateLimited(resume_at(e.headers)) from None
        raise
    note(response.headers)
    return response


def commits(repo, p):
    if p.get("commits"):
        return [(c["sha"], c["message"], c.get("author", {}).get("name", "")) for c in p["commits"]]
    before, head = p.get("before", ""), p.get("head", "")
    if not head:
        return []
    try:
        if before and set(before) != {"0"}:
            with gh_open(api(repo, f"compare/{before}...{head}")) as r:
                data = json.load(r)["commits"]
        else:
            with gh_open(api(repo, f"commits/{head}")) as r:
                data = [json.load(r)]
    except (urllib.error.URLError, ValueError, KeyError):
        return [(head, "", "")]
    return [(c["sha"], c["commit"]["message"], c["commit"]["author"]["name"]) for c in data]


def fetch(repo, etag):
    req = api(repo, "events?per_page=50")
    if etag:
        req.add_header("If-None-Match", etag)
    try:
        with gh_open(req) as r:
            return json.load(r), r.headers.get("ETag")
    except urllib.error.HTTPError as e:
        if e.code == 304:
            return None, etag
        raise


def embed(repo, ev):
    t, p = ev["type"], ev["payload"]
    if t == "PullRequestEvent":
        pr = p["pull_request"]
        if "title" not in pr:
            try:
                with gh_open(api(repo, f"pulls/{pr['number']}")) as r:
                    pr = json.load(r)
            except (urllib.error.URLError, ValueError):
                pr = {**pr, "title": "", "html_url": f"https://github.com/{repo}/pull/{pr['number']}"}
        action = p["action"]
        if action == "closed" and pr.get("merged"):
            action = "merged"
        if action not in ("opened", "reopened", "closed", "merged"):
            return None
        return {"title": f"Pull request #{pr['number']} {action}: {pr['title']}"[:256], "url": pr["html_url"],
                "description": (pr.get("body") or "")[:400], "color": COLOURS[action]}
    if t == "IssuesEvent":
        issue = p["issue"]
        if "title" not in issue:
            try:
                with gh_open(api(repo, f"issues/{issue['number']}")) as r:
                    issue = json.load(r)
            except (urllib.error.URLError, ValueError):
                issue = {**issue, "title": "", "html_url": f"https://github.com/{repo}/issues/{issue['number']}"}
        if p["action"] not in ("opened", "reopened", "closed"):
            return None
        return {"title": f"Issue #{issue['number']} {p['action']}: {issue['title']}"[:256], "url": issue["html_url"],
                "description": (issue.get("body") or "")[:400], "color": COLOURS[p["action"]]}
    if t == "PushEvent":
        branch = p.get("ref", "").removeprefix("refs/heads/")
        cs = commits(repo, p)
        if not cs:
            return None
        lines = [f"[`{sha[:7]}`](https://github.com/{repo}/commit/{sha}) {msg.splitlines()[0][:90] if msg else ''}"
                 for sha, msg, _ in cs[-10:]]
        if len(cs) > 10:
            lines.insert(0, f"...and {len(cs) - 10} earlier")
        n = len(cs)
        url = f"https://github.com/{repo}/compare/{p['before'][:12]}...{p['head'][:12]}" if n > 1 and p.get("before") \
            else f"https://github.com/{repo}/commit/{cs[-1][0]}"
        return {"title": f"{n} new commit{'s' if n != 1 else ''} to {branch}"[:256], "url": url,
                "description": "\n".join(lines)[:2000], "color": COLOURS["push"]}
    if t in ("CreateEvent", "DeleteEvent") and p.get("ref_type") in ("branch", "tag"):
        verb = "created" if t == "CreateEvent" else "deleted"
        ref = p["ref"]
        url = f"https://github.com/{repo}/tree/{ref}" if verb == "created" else f"https://github.com/{repo}"
        return {"title": f"{p['ref_type'].capitalize()} {ref} {verb}"[:256], "url": url,
                "color": COLOURS["create" if verb == "created" else "delete"]}
    if t == "ForkEvent":
        f = p["forkee"]
        return {"title": f"Forked to {f['full_name']}"[:256], "url": f["html_url"], "color": COLOURS["fork"]}
    if t == "WatchEvent" and p.get("action") == "started":
        return {"title": f"Starred {repo}", "url": f"https://github.com/{repo}/stargazers", "color": COLOURS["star"]}
    if t == "ReleaseEvent" and p["action"] == "published":
        rel = p["release"]
        return {"title": f"Released {rel.get('name') or rel['tag_name']}"[:256], "url": rel["html_url"],
                "description": (rel.get("body") or "")[:400], "color": COLOURS["published"]}
    return None


def post(repo, e, actor):
    e["author"] = {"name": actor["login"], "icon_url": actor["avatar_url"], "url": f"https://github.com/{actor['login']}"}
    e["footer"] = {"text": repo}
    body = json.dumps({"username": NAME, "avatar_url": AVATAR, "embeds": [e], "allowed_mentions": {"parse": []}}).encode()
    req = urllib.request.Request(HOOK, data=body, headers={"Content-Type": "application/json", "User-Agent": "fiordland-discord"})
    urllib.request.urlopen(req, timeout=20).close()


def fresh(ev, now):
    try:
        when = datetime.fromisoformat(ev["created_at"].replace("Z", "+00:00"))
        return when.tzinfo is not None and -300 <= now - when.timestamp() <= MAX_EVENT_AGE
    except (AttributeError, KeyError, OverflowError, ValueError):
        return False


def push_id(ev):
    if ev["type"] == "PushEvent":
        return ev["payload"].get("push_id")
    return None


def poll(repo, state):
    st = state["repos"].setdefault(repo, {})
    events, etag = fetch(repo, st.get("etag"))
    if events is None:
        return
    seen = set(st.get("seen", []))
    first = "seen" not in st
    pushes = dict.fromkeys(st.get("pushes", []))
    # Migrate existing state from event IDs without replaying a known push
    # when GitHub includes it again under a different event ID.
    for ev in events:
        key = push_id(ev)
        if ev["id"] in seen and key is not None:
            pushes[key] = None
    now = time.time()
    for ev in sorted(events, key=lambda x: int(x["id"])):
        if ev["id"] in seen:
            continue
        key = push_id(ev)
        if not first and fresh(ev, now) and (key is None or key not in pushes):
            e = embed(repo, ev)
            if e:
                e["timestamp"] = ev["created_at"]
                post(repo, e, ev["actor"])
        if key is not None:
            pushes[key] = None
        seen.add(ev["id"])
        st["seen"] = sorted(seen, key=int)[-300:]
        st["pushes"] = list(pushes)[-300:]
        if not first:
            save(state)
    # An empty first poll still establishes a baseline.
    st["seen"] = sorted(seen, key=int)[-300:]
    st["pushes"] = list(pushes)[-300:]
    st["etag"] = etag


def ordered(state):
    first = state.pop("resume", None)
    if first in REPOS:
        i = REPOS.index(first)
        return REPOS[i:] + REPOS[:i]
    return REPOS


def main():
    if not HOOK:
        sys.exit("DISCORD_WEBHOOK not set")
    state = load()
    if "repos" not in state:
        state = {"repos": {"3cfl/fiordland": state} if state else {}}
    if state.get("github_retry_at", 0) > time.time():
        return
    state.pop("github_retry_at", None)
    state.pop("next", None)
    failed = False
    try:
        for repo in ordered(state):
            if state["repos"].get(repo, {}).get("next_at", 0) > time.time():
                continue
            try:
                poll(repo, state)
            except RateLimited as e:
                state["github_retry_at"] = e.until
                state["resume"] = repo
                print(f"{repo}: GitHub rate limit; resuming after {e.until}", file=sys.stderr)
                break
            except (urllib.error.URLError, OSError, ValueError) as e:
                print(f"{repo}: {e}", file=sys.stderr)
                failed = True
            else:
                state["repos"][repo]["next_at"] = time.time() + max(RATE["interval"], 1) - 5
        if "github_retry_at" not in state and RATE["remaining"] is not None \
                and RATE["remaining"] <= LOW_WATER and RATE["reset"] > time.time():
            state["github_retry_at"] = RATE["reset"]
    finally:
        save(state)
    if failed:
        sys.exit(1)


if __name__ == "__main__":
    main()
