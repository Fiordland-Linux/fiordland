import importlib.util
import json
import pathlib

import pytest

spec = importlib.util.spec_from_file_location("cef_check", pathlib.Path(__file__).with_name("cef-check.py"))
cef_check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cef_check)

CEF_OLD = "135.0.17+gcbc1c5b+chromium-135.0.7049.52"
CEF_PREV = "157.0.1+gaaaaaaa+chromium-157.0.1.2"
CEF_NEW = "158.0.6+g23f1736+chromium-158.0.8127.89"
SUM = "c0bac72cf0bc15e49940d5e59768c6c83f5a0b883e7ae01b025bf3bb6963db07"


def pkgbuild(cef, checksum=SUM):
    return f"""pkgname=x
_cef={cef}
source=("a::git+https://example.org/a.git"
        "cef_binary_${{_cef}}_linux64_minimal.tar.bz2::https://cef-builds.spotifycdn.com/cef_binary_${{_cef//+/%2B}}_linux64_minimal.tar.bz2"
        "p.patch")
sha256sums=('SKIP'
            '{checksum}'
            '19f9527b9dd0f0edced353fb468b9062e1dfdbcc29c27789c111cfcf34f1c305')
"""


def index(*entries):
    versions = []
    for cef, channel, kinds in entries:
        versions.append(
            {
                "cef_version": cef,
                "channel": channel,
                "chromium_version": cef.split("chromium-")[1],
                "files": [{"type": k} for k in kinds],
            }
        )
    return {"linux64": {"versions": versions}, "windows64": {"versions": []}}


FULL = index(
    (CEF_NEW, "stable", ["minimal", "standard"]),
    (CEF_PREV, "stable", ["minimal"]),
    (CEF_OLD, "stable", ["minimal"]),
    ("159.0.1+gbbbbbbb+chromium-159.0.1.1", "beta", ["minimal"]),
    ("160.0.1+gccccccc+chromium-160.0.1.1", "stable", ["standard"]),
)


def test_current_pin_passes():
    problems, notes = cef_check.check(pkgbuild(CEF_NEW), FULL, 1)
    assert problems == []
    assert not any("WARNING" in n for n in notes)


def test_one_major_behind_warns_but_passes():
    problems, notes = cef_check.check(pkgbuild(CEF_PREV), FULL, 1)
    assert problems == []
    assert any("WARNING" in n for n in notes)


def test_two_majors_behind_fails():
    problems, _ = cef_check.check(pkgbuild(CEF_OLD), FULL, 1)
    assert any("major versions behind" in p for p in problems)


def test_beta_and_non_minimal_builds_are_ignored():
    builds = cef_check.stable_builds(FULL)
    assert builds[-1][1] == CEF_NEW


def test_unknown_pin_fails():
    problems, _ = cef_check.check(pkgbuild("158.0.9+gdeadbee+chromium-158.0.9999.1"), FULL, 1)
    assert any("not a stable linux64 minimal build" in p for p in problems)


def test_skip_checksum_fails():
    problems, _ = cef_check.check(pkgbuild(CEF_NEW, "SKIP"), FULL, 1)
    assert any("SKIP" in p for p in problems)


def test_empty_index_fails():
    problems, _ = cef_check.check(pkgbuild(CEF_NEW), {"linux64": {"versions": []}}, 1)
    assert problems


def test_max_behind_is_configurable():
    assert cef_check.check(pkgbuild(CEF_OLD), FULL, 30)[0] == []


def test_main_exit_codes(tmp_path, capsys):
    idx = tmp_path / "index.json"
    idx.write_text(json.dumps(FULL))
    good = tmp_path / "good"
    good.write_text(pkgbuild(CEF_NEW))
    bad = tmp_path / "bad"
    bad.write_text(pkgbuild(CEF_OLD))
    assert cef_check.main(["--pkgbuild", str(good), "--index", str(idx)]) == 0
    assert cef_check.main(["--pkgbuild", str(bad), "--index", str(idx)]) == 1
    assert cef_check.main(["--pkgbuild", str(tmp_path / "missing"), "--index", str(idx)]) == 1
    assert "FAIL cef" in capsys.readouterr().err


def test_real_pkgbuild_has_a_pinned_cef():
    text = (pathlib.Path(__file__).resolve().parent.parent / cef_check.DEFAULT_PKGBUILD).read_text()
    cef = cef_check.pinned(text)
    assert cef_check.chromium_of(cef)[0] >= 150
    assert len(cef_check.pinned_checksum(text, cef)) == 64


def test_unparseable_version_raises():
    with pytest.raises(ValueError):
        cef_check.chromium_of("nonsense")
