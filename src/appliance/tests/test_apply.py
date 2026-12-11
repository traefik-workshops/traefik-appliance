import json
import os
import shutil
import stat
import time

import pytest
import yaml

from appliance import apply as A
from appliance.params import Settings
from appliance.paths import Paths
from appliance.state import State
from appliance.static_keys import HUB_WITHOUT_TOKEN, TOP_LEVEL

STATIC = "entryPoints:\n  web:\n    address: ':80'\n"
STATIC_2 = STATIC + "api:\n  dashboard: true\n"
DYNAMIC = "http:\n  routers:\n    app:\n      rule: PathPrefix(`/`)\n      service: noop@internal\n"
TLS = "tls:\n  options:\n    modern:\n      minVersion: VersionTLS13\n"


class FakeHost:
    """Traefik keeps its old configuration when a reload fails, and serves nothing when a start fails."""

    def __init__(self, paths, broken=()):
        self.paths = paths
        self.broken = set(broken)
        self.active = False
        self.headers = {}
        self.calls = []

    def _load(self):
        rev = os.path.basename(os.readlink(self.paths.live))
        if rev in self.broken:
            return False
        doc = yaml.safe_load((self.paths.live / A.APPLIANCE_FILE).read_text())
        self.headers = doc["http"]["middlewares"]["appliance"]["headers"]["customResponseHeaders"]
        return True

    def traefik_active(self):
        return self.active

    def reload_traefik(self):
        self.calls.append("reload")
        assert self.active
        self._load()

    def restart_traefik(self):
        self.calls.append("restart")
        self.active = True
        self.headers = {}
        self._load()

    def stop_traefik(self):
        self.calls.append("stop")
        self.active = False
        self.headers = {}

    def hostname(self):
        return "edge-1"

    def revision(self):
        return self.headers.get("X-Appliance-Config-Revision") if self.active else None

    def header(self, name):
        return self.headers.get(f"X-Appliance-Config-{name}")


@pytest.fixture(autouse=True)
def fast(monkeypatch):
    monkeypatch.setattr(A, "HOT_TIMEOUT_S", 0.2)
    monkeypatch.setattr(A, "COLD_TIMEOUT_S", 0.2)
    monkeypatch.setattr(A, "POLL_S", 0.01)
    monkeypatch.setattr(A.os, "sync", lambda: None)


@pytest.fixture
def paths(tmp_path):
    p = Paths(str(tmp_path))
    p.state_dir.mkdir(parents=True)
    settings = Settings(path="site", shutdown_timeout_s=30, otlp=None, version="1.0", edition="proxy")
    p.settings.write_text(settings.to_json())
    return p


def commit(paths, rev, static=STATIC, dynamic=DYNAMIC, files=None):
    tree = paths.git / ".worktrees" / rev / "site"
    for rel, text in {"static/traefik.yaml": static, "dynamic/app.yaml": dynamic, **(files or {})}.items():
        (tree / rel).parent.mkdir(parents=True, exist_ok=True)
        (tree / rel).write_text(text)
    tmp = paths.git / ".current.tmp"
    os.symlink(f".worktrees/{rev}", tmp)
    os.replace(tmp, paths.git_current)
    time.sleep(0.01)


def move_out(paths, rev):
    """Move the worktree of rev out of git-sync's directory, and give its new path."""
    elsewhere = paths.root / "elsewhere" / rev
    elsewhere.parent.mkdir(exist_ok=True)
    os.rename(paths.git / ".worktrees" / rev, elsewhere)
    return elsewhere


def live(paths):
    return os.path.basename(os.readlink(paths.live)) if os.path.lexists(paths.live) else None


def test_no_settings_does_nothing(paths):
    paths.settings.unlink()
    commit(paths, "rev1")
    host = FakeHost(paths)
    assert A.run(paths, host, boot=True) == 0
    assert host.calls == []
    assert not os.path.lexists(paths.live)


def test_first_boot_without_git_does_nothing(paths):
    host = FakeHost(paths)
    assert A.run(paths, host, boot=True) == 0
    assert host.calls == []


def test_first_revision_cold_start(paths):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host, boot=True)
    assert host.calls == ["restart"]
    assert live(paths) == "rev1"
    assert host.revision() == "rev1"
    assert host.headers["X-Appliance-Node"] == "edge-1"
    assert host.headers["X-Appliance-Version"] == "1.0"
    state = State.load(paths)
    assert (state.applied, state.last_good, state.processed) == ("rev1", "rev1", "rev1")
    merged = yaml.safe_load((paths.snapshots / "rev1/traefik.yaml").read_text())
    assert merged["entryPoints"]["appliance"] == {"address": "127.0.0.1:9180"}
    assert stat.S_IMODE((paths.snapshots / "rev1/traefik.yaml").stat().st_mode) == 0o640


def test_dynamic_change_reloads_without_restart(paths):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", dynamic=DYNAMIC + "    other:\n      rule: Path(`/x`)\n      service: noop@internal\n")
    A.run(paths, host)
    assert host.calls == ["restart", "reload"]
    assert live(paths) == "rev2"
    assert host.revision() == "rev2"
    assert State.load(paths).last_good == "rev2"


def test_nothing_new_does_nothing(paths):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    A.run(paths, host)
    assert host.calls == ["restart"]


def test_static_change_is_pending(paths):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", static=STATIC_2)
    A.run(paths, host)
    assert host.calls == ["restart", "reload"]
    assert live(paths) == "rev1"
    assert host.revision() == "rev1"
    assert host.header("Pending") == "rev2"
    state = State.load(paths)
    assert (state.applied, state.pending) == ("rev1", "rev2")


def test_formatting_change_of_the_static_file_is_dynamic(paths):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", static="# comment\nentryPoints: {web: {address: ':80'}}\n")
    A.run(paths, host)
    assert host.revision() == "rev2"
    assert host.header("Pending") is None


def test_dynamic_commit_after_pending_static_stays_pending(paths):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", static=STATIC_2)
    A.run(paths, host)
    commit(paths, "rev3", static=STATIC_2, dynamic=DYNAMIC + "# new\n")
    A.run(paths, host)
    assert host.revision() == "rev1"
    assert host.header("Pending") == "rev3"


def test_newer_revision_without_static_change_clears_pending(paths):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", static=STATIC_2)
    A.run(paths, host)
    commit(paths, "rev3", static=STATIC)
    A.run(paths, host)
    assert host.revision() == "rev3"
    assert host.header("Pending") is None
    assert State.load(paths).pending is None


def test_failed_load_rolls_back(paths):
    commit(paths, "rev1")
    host = FakeHost(paths, broken={"rev2"})
    A.run(paths, host)
    commit(paths, "rev2", dynamic=DYNAMIC + "# x\n")
    A.run(paths, host)
    assert live(paths) == "rev1"
    assert host.calls == ["restart", "reload", "reload"]
    assert host.revision() == "rev1"
    assert host.header("Refused") == "rev2"
    state = State.load(paths)
    assert (state.refused_rev, state.applied, state.last_good) == ("rev2", "rev1", "rev1")
    assert "did not load" in state.refused_reason


def test_refused_revision_sets_header_and_keeps_live(paths):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", dynamic="http: [\n")
    A.run(paths, host)
    assert live(paths) == "rev1"
    assert host.revision() == "rev1"
    assert host.header("Refused") == "rev2"
    assert not (paths.snapshots / "rev2").exists()
    state = State.load(paths)
    assert "dynamic/app.yaml" in state.refused_reason
    assert state.processed == "rev2"


@pytest.mark.parametrize(
    "files",
    [
        {"dynamic/app.yaml": "x: !!int foo\n"},
        # The decoder can build this static file, but the dump of the merged file needs more recursion.
        {"static/traefik.yaml": STATIC + "global:\n  x: " + "[" * 400 + "]" * 400 + "\n"},
    ],
)
def test_bad_tag_or_deep_nesting_is_refused_without_an_error(paths, files):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", files=files)
    assert A.run(paths, host) == 0
    state = State.load(paths)
    assert (state.processed, state.refused_rev) == ("rev2", "rev2")
    assert host.revision() == "rev1"


@pytest.mark.parametrize("link", ["current", "worktree"])
def test_a_link_out_of_the_git_sync_worktrees_is_not_read(paths, link, capsys):
    commit(paths, "rev1")
    elsewhere = move_out(paths, "rev1")
    if link == "current":
        os.unlink(paths.git_current)
        os.symlink(elsewhere, paths.git_current)
    else:
        os.symlink(elsewhere, paths.git / ".worktrees/rev1")
    host = FakeHost(paths)
    assert A.run(paths, host, boot=True) == 0
    assert host.calls == []
    assert not paths.snapshots.exists()
    assert State.load(paths).processed is None
    assert "appliance-apply: git/current is not a worktree of git-sync, so it is not read\n" in capsys.readouterr().out


def test_dynamic_directory_that_links_to_the_secrets_is_refused_without_a_write(paths):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    paths.secrets.mkdir()
    commit(paths, "rev2")
    tree = paths.git / ".worktrees/rev2/site"
    shutil.rmtree(tree / "dynamic")
    os.symlink("secrets", tree / "dynamic")
    assert A.run(paths, host) == 0
    assert State.load(paths).refused_rev == "rev2"
    assert host.revision() == "rev1"
    assert os.listdir(paths.secrets) == []


@pytest.mark.parametrize("key", TOP_LEVEL)
@pytest.mark.parametrize("value", [1, True, [1], "x", None])
def test_static_value_of_the_wrong_shape_is_refused_without_an_error(paths, key, value):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", static=yaml.safe_dump({key: value}))
    assert A.run(paths, host) == 0
    state = State.load(paths)
    assert state.processed == "rev2"
    if key == "hub":
        assert (state.refused_rev, state.refused_reason) == ("rev2", HUB_WITHOUT_TOKEN)
    elif value is not None:
        assert state.refused_rev == "rev2"
        assert state.refused_reason == f"static/traefik.yaml: the key {key} must be a mapping"
    else:
        # Traefik ignores a key whose value is null.
        assert state.refused_rev is None


@pytest.mark.parametrize("name", ["appliance", "Appliance"])
def test_appliance_entry_point_is_refused(paths, name):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", static=f"entryPoints:\n  {name}:\n    address: ':81'\n")
    A.run(paths, host)
    state = State.load(paths)
    assert state.refused_rev == "rev2" and "reserved" in state.refused_reason


def test_refused_header_stays_after_a_later_apply(paths):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", dynamic="http: [\n")
    A.run(paths, host)
    commit(paths, "rev3", dynamic=DYNAMIC + "# fixed\n")
    A.run(paths, host)
    assert host.revision() == "rev3"
    assert host.header("Refused") == "rev2"


def reboot(paths, broken=()):
    host = FakeHost(paths, broken)
    A.run(paths, host, boot=True)
    return host


def test_reboot_starts_applied_and_keeps_static_pending(paths):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", static=STATIC_2)
    A.run(paths, host)
    host = reboot(paths)
    assert host.calls == ["restart"]
    assert host.revision() == "rev1"
    assert host.header("Pending") == "rev2"
    assert live(paths) == "rev1"


def test_reboot_without_git_starts_applied(paths):
    commit(paths, "rev1")
    A.run(paths, FakeHost(paths))
    os.unlink(paths.git_current)
    host = reboot(paths)
    assert host.calls == ["restart"]
    assert host.revision() == "rev1"


def test_reboot_then_new_dynamic_commit_is_hot(paths):
    commit(paths, "rev1")
    A.run(paths, FakeHost(paths))
    host = reboot(paths)
    commit(paths, "rev2", dynamic=DYNAMIC + "# x\n")
    A.run(paths, host)
    assert host.calls == ["restart", "reload"]
    assert host.revision() == "rev2"


def test_boot_after_bad_commit_serves_last_good(paths):
    commit(paths, "rev1")
    host = FakeHost(paths, broken={"rev2"})
    A.run(paths, host)
    commit(paths, "rev2", dynamic=DYNAMIC + "# x\n")
    A.run(paths, host)
    host = reboot(paths, broken={"rev2"})
    assert host.revision() == "rev1"
    assert host.header("Refused") == "rev2"


def test_first_boot_bad_revision_keeps_traefik_stopped(paths):
    commit(paths, "rev1")
    host = FakeHost(paths, broken={"rev1"})
    A.run(paths, host, boot=True)
    assert host.calls == ["restart", "stop"]
    assert not host.active
    assert not os.path.lexists(paths.live)
    state = State.load(paths)
    assert (state.refused_rev, state.applied, state.last_good) == ("rev1", None, None)


def test_first_boot_bad_revision_retried_at_next_boot(paths):
    commit(paths, "rev1")
    A.run(paths, FakeHost(paths, broken={"rev1"}), boot=True)
    host = reboot(paths)
    assert host.revision() == "rev1"


def test_first_boot_timeout_retried_at_the_next_run(paths):
    commit(paths, "rev1")
    A.run(paths, FakeHost(paths, broken={"rev1"}), boot=True)
    host = FakeHost(paths)
    A.run(paths, host)
    assert host.revision() == "rev1"
    assert State.load(paths).applied == "rev1"


def test_first_boot_refused_revision_then_good_commit(paths):
    commit(paths, "rev1", static="entryPoints: [\n")
    host = FakeHost(paths)
    A.run(paths, host, boot=True)
    assert host.calls == []
    commit(paths, "rev2")
    A.run(paths, host)
    assert host.revision() == "rev2"
    assert host.header("Refused") == "rev1"


def test_stopped_traefik_starts_live_first(paths):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    host.stop_traefik()
    host.calls.clear()
    commit(paths, "rev2", dynamic=DYNAMIC + "# x\n")
    A.run(paths, host)
    assert host.calls == ["restart", "reload"]
    assert host.revision() == "rev2"


def test_cold_rollback_restarts(paths):
    commit(paths, "rev1")
    host = FakeHost(paths, broken={"rev2"})
    A.run(paths, host)
    host.stop_traefik()
    host.calls.clear()
    os.unlink(paths.live)
    commit(paths, "rev2", dynamic=DYNAMIC + "# x\n")
    A.run(paths, host)
    assert host.calls == ["restart", "restart"]
    assert host.revision() == "rev1"
    assert live(paths) == "rev1"
    assert host.header("Refused") == "rev2"


def test_retention_keeps_last_good(paths):
    commit(paths, "rev1")
    broken = {f"rev{i}" for i in range(2, 9)}
    host = FakeHost(paths, broken)
    A.run(paths, host)
    for i in range(2, 9):
        commit(paths, f"rev{i}", dynamic=DYNAMIC + f"# {i}\n")
        A.run(paths, host)
    kept = sorted(p.name for p in paths.snapshots.iterdir())
    assert kept == ["rev1", "rev4", "rev5", "rev6", "rev7", "rev8"]


def test_retention_removes_an_unfinished_snapshot(paths):
    # A run that stops while it makes a snapshot cannot remove it, and it can hold plaintext.
    commit(paths, "rev1")
    unfinished = paths.snapshots / ".tmp-rev0" / "dynamic"
    unfinished.mkdir(parents=True)
    (unfinished / "tls.yaml").write_text(TLS)
    A.run(paths, FakeHost(paths))
    assert sorted(p.name for p in paths.snapshots.iterdir()) == ["rev1"]


def test_secret_modes_fixed(paths):
    paths.secrets.mkdir(mode=0o777)
    os.chmod(paths.secrets, 0o777)
    key = paths.secrets / "tls.key"
    key.write_text("KEY")
    os.chmod(key, 0o666)
    A.run(paths, FakeHost(paths))
    assert stat.S_IMODE(paths.secrets.stat().st_mode) == 0o750
    assert stat.S_IMODE(key.stat().st_mode) == 0o640


def test_state_round_trip(paths):
    state = State(processed="a", applied="a", pending="b", refused_rev="c", refused_reason="r", last_good="a")
    state.save(paths)
    assert State.load(paths) == state
    assert json.loads(paths.state.read_text())["refused_reason"] == "r"


@pytest.mark.parametrize("text", ["", "{\"processed\": \"re", "\0\0\0"])
def test_state_file_cut_by_a_power_loss_keeps_the_live_revision(paths, text, capsys):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", dynamic="x: !!int foo\n")
    A.run(paths, host)
    paths.state.write_text(text)
    host = reboot(paths)
    assert (host.revision(), host.header("Refused")) == ("rev1", "rev2")
    assert State.load(paths).applied == "rev1"
    message = "appliance-apply: state.json does not decode, so the state starts from the live revision\n"
    assert message in capsys.readouterr().out


def test_state_file_cut_by_a_power_loss_on_a_vm_that_serves_nothing(paths):
    commit(paths, "rev1")
    A.run(paths, FakeHost(paths, broken={"rev1"}), boot=True)
    paths.state.write_text("")
    assert reboot(paths).revision() == "rev1"


def test_state_file_cut_by_a_power_loss_keeps_a_static_change_pending(paths):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", static=STATIC_2)
    A.run(paths, host)
    paths.state.write_text("")
    host = reboot(paths)
    assert (host.revision(), host.header("Pending")) == ("rev1", "rev2")
    assert live(paths) == "rev1"


def test_snapshot_is_on_the_disk_before_live_points_to_it(paths, monkeypatch):
    synced_while_live_was = []
    monkeypatch.setattr(A.os, "sync", lambda: synced_while_live_was.append(live(paths)))
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", dynamic=DYNAMIC + "# x\n")
    A.run(paths, host)
    assert synced_while_live_was == [None, "rev1"]


class PowerLoss(Exception):
    pass


class LosesPowerDuringProbe(FakeHost):
    def revision(self):
        raise PowerLoss


def test_reboot_during_the_probe_starts_the_applied_revision(paths):
    commit(paths, "rev1")
    A.run(paths, FakeHost(paths))
    commit(paths, "rev2", dynamic=DYNAMIC + "# x\n")
    host = LosesPowerDuringProbe(paths, broken={"rev2"})
    host.active = True
    with pytest.raises(PowerLoss):
        A.run(paths, host)
    assert live(paths) == "rev2"
    host = reboot(paths, broken={"rev2"})
    assert host.calls[0] == "restart"
    assert live(paths) == "rev1"
    assert host.revision() == "rev1"
    assert host.header("Refused") == "rev2"
    assert State.load(paths).applied == "rev1"


def test_reboot_during_the_first_cold_start_keeps_traefik_stopped(paths):
    commit(paths, "rev1")
    host = LosesPowerDuringProbe(paths, broken={"rev1"})
    with pytest.raises(PowerLoss):
        A.run(paths, host, boot=True)
    assert live(paths) == "rev1"
    host = reboot(paths, broken={"rev1"})
    assert host.calls == ["restart", "stop"]
    assert not os.path.lexists(paths.live)
    assert State.load(paths).refused_rev == "rev1"


def test_error_while_processing_keeps_the_revision_for_the_next_run(paths, monkeypatch):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", dynamic=DYNAMIC + "# x\n")
    real = A.make_snapshot

    def full_disk(*args):
        raise OSError(28, "No space left on device")

    monkeypatch.setattr(A, "make_snapshot", full_disk)
    assert A.run(paths, host) == 1
    assert State.load(paths).processed == "rev1"
    assert host.revision() == "rev1"
    monkeypatch.setattr(A, "make_snapshot", real)
    assert A.run(paths, host) == 0
    assert host.revision() == "rev2"



def test_sops_revision_is_applied_and_serves_again_after_a_reboot(paths, age_key):
    paths.sops_age_key.write_text(age_key.identity + "\n")
    commit(paths, "rev1", files={"dynamic/tls.sops.yaml": age_key.encrypt(TLS)})
    A.run(paths, FakeHost(paths), boot=True)
    host = reboot(paths)
    assert host.revision() == "rev1"
    assert yaml.safe_load((paths.live / "dynamic/tls.yaml").read_text()) == yaml.safe_load(TLS)
    assert not os.path.lexists(paths.live / "dynamic/tls.sops.yaml")


def test_sops_revision_that_does_not_decrypt_is_refused(paths, age_key, other_age_key, capsys):
    paths.sops_age_key.write_text(age_key.identity + "\n")
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", files={"dynamic/tls.sops.yaml": other_age_key.encrypt(TLS)})
    A.run(paths, host)
    reason = "dynamic/tls.sops.yaml: the age key of the appliance cannot decrypt the file"
    assert (host.revision(), host.header("Refused")) == ("rev1", "rev2")
    assert State.load(paths).refused_reason == reason
    out = capsys.readouterr().out
    assert f"appliance-apply: refused rev2: {reason}\n" in out
    assert age_key.identity not in out and other_age_key.identity not in out


def test_sops_file_without_an_age_key_is_refused(paths, capsys):
    commit(paths, "rev1")
    host = FakeHost(paths)
    A.run(paths, host)
    commit(paths, "rev2", files={"dynamic/tls.sops.yaml": "sops: {}\n"})
    A.run(paths, host)
    reason = "dynamic/tls.sops.yaml: the file is a SOPS file, but the parameters give no age key"
    assert (host.revision(), host.header("Refused")) == ("rev1", "rev2")
    assert State.load(paths).refused_reason == reason
    assert f"appliance-apply: refused rev2: {reason}\n" in capsys.readouterr().out
