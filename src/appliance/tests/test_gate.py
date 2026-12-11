import pytest

from appliance import gate as gate_module
from appliance.gate import Gate, nft_script


def feed(gate, values):
    return [gate.observe(v) for v in values]


def test_starts_closed():
    assert Gate().state == "closed"


def test_opens_after_three_good():
    gate = Gate()
    assert feed(gate, [True, True, True]) == [None, None, "open"]
    assert gate.state == "open"
    assert feed(gate, [True, True]) == [None, None]


def test_failure_resets_the_good_count():
    gate = Gate()
    assert feed(gate, [True, True, False, True, True]) == [None] * 5
    assert gate.observe(True) == "open"


def test_closes_after_three_bad():
    gate = Gate()
    feed(gate, [True] * 3)
    assert feed(gate, [False, False, False]) == [None, None, "close"]
    assert gate.state == "closed"
    assert feed(gate, [False]) == [None]


def test_single_failure_does_not_close():
    gate = Gate()
    feed(gate, [True] * 3)
    assert feed(gate, [False, True, False, False, True]) == [None] * 5
    assert gate.state == "open"


def test_nft_scripts_are_atomic():
    for state, body in (("open", ["accept"]), ("closed", ["meta l4proto tcp reject with tcp reset", "drop"])):
        lines = nft_script(state).strip().splitlines()
        assert lines[0] == "flush chain inet appliance gate"
        assert [line for line in lines if line.startswith("flush")] == lines[:1]
        assert lines[1:] == [f"add rule inet appliance gate {rule}" for rule in body]


def test_close_writes_the_closed_rules_and_exits(monkeypatch):
    applied = []
    monkeypatch.setattr(gate_module, "apply_state", applied.append)

    def no_probe(*args):
        raise AssertionError("--close must not probe")

    monkeypatch.setattr(gate_module, "probe_revision", no_probe)
    assert gate_module.main(["--close"]) == 0
    assert applied == ["closed"]


def test_writes_the_rules_on_each_tick_and_prints_only_changes(monkeypatch, capsys):
    scripts = []
    monkeypatch.setattr(gate_module.subprocess, "run", lambda cmd, input, **kwargs: scripts.append(input))
    monkeypatch.setattr(gate_module.time, "sleep", lambda seconds: None)
    probes = ["rev"] * 4
    monkeypatch.setattr(gate_module, "probe_revision", lambda timeout: probes.pop())
    with pytest.raises(IndexError):
        gate_module.main([])
    assert scripts == [nft_script("closed")] * 3 + [nft_script("open")] * 2
    assert capsys.readouterr().out == "appliance-gate: closed\nappliance-gate: open\n"
