from pathlib import Path

from appliance.paths import Paths


def test_paths_are_under_the_root(tmp_path):
    paths = Paths(str(tmp_path))
    state = tmp_path / "var/lib/appliance"
    assert paths.state_dir == state
    assert paths.params == state / "params.json"
    assert paths.settings == state / "settings.json"
    assert paths.edition == state / "edition"
    assert paths.secrets == state / "secrets"
    assert paths.git_current == state / "git/current"
    assert paths.git_synced == state / "git/.synced"
    assert paths.snapshots == state / "snapshots"
    assert paths.live == state / "live"
    assert paths.state == state / "state.json"
    assert paths.params_error == state / "params.error"
    assert paths.network_file == tmp_path / "run/systemd/network/10-appliance.network"
    assert paths.timesyncd_dropin == tmp_path / "run/systemd/timesyncd.conf.d/appliance.conf"
    assert paths.traefik_dropin == tmp_path / "run/systemd/system/traefik.service.d/50-appliance.conf"
    assert paths.user_data == tmp_path / "var/lib/cloud/instance/user-data.txt"
    assert paths.apply_lock == tmp_path / "run/appliance/apply.lock"


def test_root_comes_from_the_environment(monkeypatch, tmp_path):
    monkeypatch.setenv("APPLIANCE_ROOT", str(tmp_path))
    assert Paths().root == tmp_path


def test_only_the_real_root_changes_owners(tmp_path):
    assert Paths("/").real
    assert not Paths(str(tmp_path)).real
