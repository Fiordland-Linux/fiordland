import json
import runpy
import threading
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

import pytest

MON = 1796601600
NEXT_WEEK = MON + 7 * 86400


@pytest.fixture
def mod():
    return runpy.run_path(str(Path(__file__).with_name("countme-server.py")))


@pytest.fixture
def clock():
    return {"t": MON + 3600}


@pytest.fixture
def counter(mod, tmp_path, clock):
    return mod["Counter"](str(tmp_path / "counts.json"), per_address=2, now=lambda: clock["t"])


def test_week_label(mod):
    assert mod["week_of"](MON) == "2026-W50"
    assert mod["week_of"](MON - 1) == "2026-W49"


def test_counts_only_valid_ages(counter):
    assert counter.hit("2", "a")
    assert not counter.hit("9", "b")
    assert not counter.hit("", "b")
    assert not counter.hit("2; drop", "b")
    w = counter.stats()["weeks"]
    assert len(w) == 1 and w[0]["users"] == 1 and w[0]["new"] == 0


def test_per_address_cap_resets_each_week(counter, clock):
    assert counter.hit("3", "1.2.3.4")
    assert counter.hit("3", "1.2.3.4")
    assert not counter.hit("3", "1.2.3.4")
    assert counter.hit("3", "5.6.7.8")
    clock["t"] = NEXT_WEEK + 60
    assert counter.hit("3", "1.2.3.4")


def test_address_table_is_capped(mod, tmp_path, clock):
    c = mod["Counter"](str(tmp_path / "c.json"), per_address=2, now=lambda: clock["t"], max_addresses=2)
    assert c.hit("2", "a") and c.hit("2", "b")
    assert not c.hit("2", "c")
    assert c.hit("2", "a")
    assert c.stats()["weeks"][0]["users"] == 3


def test_stats_split_new_and_complete(counter, clock):
    counter.hit("1", "a")
    counter.hit("2", "b")
    counter.hit("4", "c")
    clock["t"] = NEXT_WEEK + 60
    counter.hit("3", "a")
    weeks = counter.stats()["weeks"]
    assert [w["week"] for w in weeks] == ["2026-W50", "2026-W51"]
    assert weeks[0] == {"week": "2026-W50", "complete": True, "users": 2, "new": 1,
                        "ages": {"1": 1, "2": 1, "3": 0, "4": 1}}
    assert weeks[1]["complete"] is False and weeks[1]["users"] == 1


def test_state_has_no_addresses_and_survives_restart(mod, counter, tmp_path, clock):
    counter.hit("2", "203.0.113.7")
    raw = (tmp_path / "counts.json").read_text()
    assert "203.0.113" not in raw
    assert json.loads(raw) == {"weeks": {"2026-W50": {"1": 0, "2": 1, "3": 0, "4": 0}}}
    again = mod["Counter"](str(tmp_path / "counts.json"), now=lambda: clock["t"])
    assert again.stats()["weeks"][0]["users"] == 1


def test_bad_state_file_starts_empty(mod, tmp_path):
    p = tmp_path / "counts.json"
    p.write_text("{nope")
    assert mod["Counter"](str(p)).stats() == {"weeks": []}


def test_http(mod, counter):
    srv = ThreadingHTTPServer(("127.0.0.1", 0), mod["handler_for"](counter))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{srv.server_address[1]}"
    try:
        def get(path, agent="fiordland-countme/1", ip="198.51.100.1"):
            req = urllib.request.Request(base + path, headers={"User-Agent": agent, "CF-Connecting-IP": ip})
            with urllib.request.urlopen(req) as r:
                return r.status, r.headers, r.read()
        code, headers, _ = get("/countme?age=2")
        assert code == 204 and headers["Cache-Control"] == "no-store"
        assert get("/countme?age=2", agent="Mozilla/5.0")[0] == 204
        code, headers, body = get("/stats.json")
        assert code == 200 and headers["Content-Type"] == "application/json"
        assert json.loads(body)["weeks"][0]["users"] == 1
        with pytest.raises(urllib.error.HTTPError) as e:
            get("/other")
        assert e.value.code == 404
    finally:
        srv.shutdown()
