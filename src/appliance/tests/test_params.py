import copy
import json
import stat

import jsonschema
import pytest
import yaml

from appliance import params as P
from appliance.paths import Paths

SECRET = "s3cr3t-T0K3N"
# The form of an age key, but not a key: the checksum is wrong.
AGE_KEY = "AGE-SECRET-KEY-1" + "QPZRY9X8GF2TVDW0S3JN54KHCE6MUA7L" + "Q" * 26
PQ_AGE_KEY = "AGE-SECRET-KEY-PQ-1" + "QPZRY9X8GF2TVDW0S3JN54KHCE6MUA7L" + "Q" * 26

MINIMAL = {
    "version": 1,
    "config": {"source": "git", "git": {"url": "https://git.example/edge/conf.git"}},
}


def minimal(**changes):
    p = copy.deepcopy(MINIMAL)
    p.update(changes)
    return p


def with_git(**git):
    p = minimal()
    p["config"]["git"].update(git)
    return p


def user_data(params):
    return "#cloud-config\n" + yaml.safe_dump({"hostname": "edge-1", "traefik_appliance": params})


@pytest.fixture
def root(tmp_path, monkeypatch):
    monkeypatch.setenv("APPLIANCE_ROOT", str(tmp_path))
    system_ca = tmp_path / "system-ca.pem"
    system_ca.write_text("SYSTEM-CA\n")
    monkeypatch.setenv("APPLIANCE_SYSTEM_CA", str(system_ca))
    monkeypatch.setenv("APPLIANCE_VERSION", "0.1.0-test")
    monkeypatch.setenv("APPLIANCE_HUB_BINARY", "/test/bin/traefik-hub")
    return tmp_path


def run_main(root, params):
    paths = Paths(str(root))
    paths.user_data.parent.mkdir(parents=True, exist_ok=True)
    text = params if isinstance(params, str) else user_data(params)
    paths.user_data.write_text(text)
    return P.main([]), paths


def refused(params):
    with pytest.raises(P.ParamsError) as err:
        P.validate(params)
    return err.value


def mode(path):
    return stat.S_IMODE(path.stat().st_mode)


def test_minimal_valid():
    P.validate(minimal())
    resolved = P.with_defaults(minimal())
    git = resolved["config"]["git"]
    assert git["ref"] is None
    assert git["path"] == ""
    assert git["period"] == "60s"
    assert resolved["traefik"]["shutdown_timeout"] == "30s"


def test_full_example_valid():
    P.validate(
        {
            "version": 1,
            "network": {
                "address": "10.0.0.10/24",
                "gateway": "10.0.0.1",
                "dns": ["10.0.0.2"],
                "search": ["corp.example"],
                "routes": [{"to": "172.16.0.0/12", "via": "10.0.0.254"}],
            },
            "ntp": ["ntp.corp.example"],
            "ca_bundle": "-----BEGIN CERTIFICATE-----\n",
            "proxy": {"url": "http://proxy.corp:3128", "no_proxy": ["10.0.0.0/8"]},
            "config": {
                "source": "git",
                "git": {
                    "url": "https://git.corp.example/edge/conf.git",
                    "ref": "main",
                    "path": "sites/eu-edge",
                    "period": "60s",
                    "auth": {"token": "abc"},
                },
            },
            "traefik": {"hub_token": "abc", "shutdown_timeout": "30s"},
            "otlp": {
                "endpoint": "https://otel.corp:4318",
                "headers": {"Authorization": "Bearer abc"},
                "resource_attributes": {"deployment.environment": "prod"},
            },
        }
    )


def test_unknown_key_refused():
    assert refused(minimal(bogus=1)).key == "bogus"
    assert refused(with_git(branch="main")).key == "config.git.branch"


def test_unknown_version_refused():
    err = refused(minimal(version=9))
    assert err.key == "version"
    assert refused({"config": MINIMAL["config"]}).key == "version"


def test_missing_git_url_refused():
    p = minimal()
    del p["config"]["git"]["url"]
    assert refused(p).key == "config.git.url"


def test_unknown_source_refused():
    p = minimal()
    p["config"]["source"] = "s3"
    assert refused(p).key == "config.source"


def test_bad_duration_refused():
    assert refused(minimal(traefik={"shutdown_timeout": "30"})).key == "traefik.shutdown_timeout"
    assert refused(with_git(period="1d")).key == "config.git.period"


def test_path_must_stay_in_the_repository():
    assert refused(with_git(path="../other")).key == "config.git.path"
    assert refused(with_git(path="/etc")).key == "config.git.path"


def test_bad_address_refused():
    assert refused(minimal(network={"address": "10.0.0.300/24"})).key == "network.address"
    assert refused(minimal(network={"address": "10.0.0.10"})).key == "network.address"
    assert refused(minimal(network={"dns": ["nope"]})).key == "network.dns.0"


def test_token_needs_https():
    err = refused(with_git(url="git://git.example/conf.git", auth={"token": "abc"}))
    assert err.key == "config.git.auth.token"
    P.validate(with_git(auth={"token": "abc"}))


def test_ssh_key_needs_ssh_url_and_known_hosts():
    key = "-----BEGIN OPENSSH PRIVATE KEY-----\n"
    hosts = "git.example ssh-ed25519 AAAA"
    assert refused(with_git(auth={"ssh_key": key, "known_hosts": hosts})).key == (
        "config.git.auth.ssh_key"
    )
    err = refused(with_git(url="git@git.example:edge/conf.git", auth={"ssh_key": key}))
    assert err.key == "config.git.auth.known_hosts"
    P.validate(with_git(url="git@git.example:edge/conf.git", auth={"ssh_key": key, "known_hosts": hosts}))
    P.validate(with_git(url="ssh://git@git.example/conf.git", auth={"ssh_key": key, "known_hosts": hosts}))


def test_token_and_ssh_key_together_refused():
    err = refused(
        with_git(
            url="ssh://git@git.example/conf.git",
            auth={"token": "abc", "ssh_key": "k", "known_hosts": "h"},
        )
    )
    assert err.key == "config.git.auth"


def test_unknown_url_form_refused():
    assert refused(with_git(url="ftp://git.example/conf.git")).key == "config.git.url"


SECRET_CASES = [
    with_git(url="http://git.example/conf.git", auth={"token": SECRET}),
    minimal(otlp={"endpoint": SECRET}),
    minimal(otlp={"endpoint": "https://otel:4318", "headers": {"Authorization": [SECRET]}}),
    minimal(traefik={"hub_token": SECRET, "shutdown_timeout": SECRET}),
    minimal(traefik={"hub_token": [SECRET]}),
    minimal(version=SECRET),
    minimal(bogus=SECRET),
    minimal(network={"address": SECRET}),
    with_git(url=SECRET),
    with_git(path=SECRET + "/../.."),
    with_git(url="https://git.example/c.git", auth={"token": SECRET, "ssh_key": SECRET}),
    with_git(sops={"age_key": SECRET}),
    with_git(sops={"age_key": AGE_KEY + "\n" + SECRET}),
    with_git(sops={"age_key": [SECRET]}),
]


@pytest.mark.parametrize("params", SECRET_CASES)
def test_errors_never_show_secret_values(params, root, capsys):
    err = refused(params)
    assert SECRET not in str(err)
    code, paths = run_main(root, params)
    out = capsys.readouterr()
    assert code == 0
    assert SECRET not in out.out + out.err
    assert "appliance: invalid parameters: " in out.out
    assert SECRET not in paths.params_error.read_text()


def test_invalid_yaml_never_shows_content(root, capsys):
    code, paths = run_main(root, "#cloud-config\ntraefik_appliance: [" + SECRET + "\n")
    out = capsys.readouterr().out
    assert code == 0
    assert "appliance: invalid parameters: user-data:" in out
    assert SECRET not in out


def test_yaml_value_that_does_not_decode_is_invalid(root, capsys):
    code, paths = run_main(root, "#cloud-config\ntraefik_appliance:\n  version: !!int " + SECRET + "\n")
    out = capsys.readouterr().out
    assert code == 0
    assert out == "appliance: invalid parameters: user-data: is not valid YAML\n"
    assert paths.params_error.read_text() == "user-data: is not valid YAML\n"


@pytest.mark.parametrize("data", [b"#cloud-config\n\xff\n", b"\x1f\x8b\x08\x00"])
def test_user_data_that_is_not_text_is_invalid(root, capsys, data):
    paths = Paths(str(root))
    paths.user_data.parent.mkdir(parents=True, exist_ok=True)
    paths.user_data.write_bytes(data)
    assert P.main([]) == 0
    assert capsys.readouterr().out == "appliance: invalid parameters: user-data: is not valid YAML\n"
    assert paths.params_error.read_text() == "user-data: is not valid YAML\n"


def test_invalid_params_render_nothing_else(root, capsys):
    code, paths = run_main(root, minimal(version=9))
    assert code == 0
    assert capsys.readouterr().out.strip() == "appliance: invalid parameters: version: unknown version"
    assert paths.params_error.exists()
    for path in (paths.params, paths.settings, paths.gitsync_env, paths.network_file, paths.traefik_dropin):
        assert not path.exists()
    assert paths.ca_bundle.read_text() == "SYSTEM-CA\n"


def test_missing_key_is_invalid(root, capsys):
    code, paths = run_main(root, "#cloud-config\nhostname: edge-1\n")
    assert "appliance: invalid parameters: traefik_appliance: is required" in capsys.readouterr().out
    assert not paths.settings.exists()


def test_valid_params_are_stored(root):
    params = with_git(path="sites/eu-edge/", auth={"token": "abc"})
    code, paths = run_main(root, params)
    assert code == 0
    assert json.loads(paths.params.read_text()) == params
    assert mode(paths.params) == 0o600
    settings = json.loads(paths.settings.read_text())
    assert settings == {
        "path": "sites/eu-edge",
        "shutdown_timeout_s": 30,
        "otlp": None,
        "version": "0.1.0-test",
        "edition": "proxy",
    }
    assert mode(paths.settings) == 0o600
    assert not paths.params_error.exists()


def test_settings_load_round_trip(root):
    _, paths = run_main(root, minimal(otlp={"endpoint": "http://otel:4318"}))
    settings = P.Settings.load(paths)
    assert settings.otlp == {"endpoint": "http://otel:4318"}
    assert settings.shutdown_timeout_s == 30


def test_hub_edition_with_token(root):
    _, paths = run_main(root, minimal(traefik={"hub_token": "hub-abc"}))
    assert paths.hub_token.read_text() == "hub-abc"
    assert mode(paths.hub_token) == 0o640
    assert mode(paths.secrets) == 0o750
    assert paths.traefik_dropin.read_text() == (
        "[Service]\nTimeoutStopSec=45s\n"
        "ExecStart=\nExecStart=/test/bin/traefik-hub --configFile=/etc/traefik/traefik.yaml\n"
    )


def test_proxy_edition_without_token(root):
    _, paths = run_main(root, minimal())
    assert not paths.hub_token.exists()
    assert "ExecStart" not in paths.traefik_dropin.read_text()


def test_gitsync_env_plain(root):
    _, paths = run_main(root, with_git(ref="main"))
    env = paths.gitsync_env.read_text()
    assert 'GITSYNC_REPO="https://git.example/edge/conf.git"\n' in env
    assert 'GITSYNC_REF="main"\n' in env
    assert 'GITSYNC_PERIOD="60s"\n' in env
    assert "PASSWORD" not in env and "SSH_KEY" not in env
    assert mode(paths.gitsync_env) == 0o600


def test_gitsync_env_without_ref_uses_default_branch(root):
    _, paths = run_main(root, minimal())
    assert "GITSYNC_REF" not in paths.gitsync_env.read_text()


def test_gitsync_env_token(root):
    _, paths = run_main(root, with_git(auth={"token": "git-T0K3N"}))
    env = paths.gitsync_env.read_text()
    assert 'GITSYNC_USERNAME="appliance"\n' in env
    assert f'GITSYNC_PASSWORD_FILE="{paths.git_secret / "token"}"\n' in env
    assert (paths.git_secret / "token").read_text() == "git-T0K3N"
    assert mode(paths.git_secret / "token") == 0o640
    assert "git-T0K3N" not in env


def test_gitsync_env_ssh(root):
    _, paths = run_main(
        root,
        with_git(url="git@git.example:conf.git", auth={"ssh_key": "KEY", "known_hosts": "HOSTS"}),
    )
    env = paths.gitsync_env.read_text()
    assert f'GITSYNC_SSH_KEY_FILE="{paths.git_secret / "ssh"}"\n' in env
    assert f'GITSYNC_SSH_KNOWN_HOSTS_FILE="{paths.git_secret / "known_hosts"}"\n' in env
    assert (paths.git_secret / "ssh").read_text() == "KEY\n"
    assert (paths.git_secret / "known_hosts").read_text() == "HOSTS\n"


def test_gitsync_env_proxy_only_for_git(root):
    params = minimal(proxy={"url": "http://proxy.corp:3128", "no_proxy": ["10.0.0.0/8", ".corp.example"]})
    _, paths = run_main(root, params)
    env = paths.gitsync_env.read_text()
    for name in ("HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy"):
        assert f'{name}="http://proxy.corp:3128"\n' in env
    assert 'NO_PROXY="10.0.0.0/8,.corp.example"\n' in env
    holders = [
        f
        for f in root.rglob("*")
        if f.is_file() and f not in (paths.params, paths.user_data) and "proxy.corp" in f.read_text()
    ]
    assert holders == [paths.gitsync_env]


def test_ca_bundle_appends_the_operator_bundle(root):
    _, paths = run_main(root, minimal(ca_bundle="OPERATOR-CA"))
    assert paths.ca_bundle.read_text() == "SYSTEM-CA\nOPERATOR-CA\n"
    assert mode(paths.ca_bundle) == 0o644


def test_network_and_ntp_files(root):
    _, paths = run_main(root, minimal(network={"address": "10.0.0.10/24"}, ntp=["ntp.example"]))
    assert "Address=10.0.0.10/24" in paths.network_file.read_text()
    assert paths.timesyncd_dropin.read_text() == "[Time]\nNTP=ntp.example\n"


def test_network_match_from_environment(root, monkeypatch):
    monkeypatch.setenv("APPLIANCE_NET_MATCH", "Name=eth1")
    _, paths = run_main(root, minimal())
    assert "Name=eth1" in paths.network_file.read_text()


def test_no_ntp_no_dropin(root):
    _, paths = run_main(root, minimal())
    assert not paths.timesyncd_dropin.exists()


def test_stored_params_win(root):
    paths = Paths(str(root))
    paths.state_dir.mkdir(parents=True)
    paths.params.write_text(json.dumps(with_git(url="https://stored.example/conf.git")))
    run_main(root, with_git(url="https://new.example/conf.git"))
    assert "stored.example" in paths.gitsync_env.read_text()
    assert "new.example" not in paths.gitsync_env.read_text()


def test_a_lost_hub_binary_variable_stops_before_any_file(root, monkeypatch):
    monkeypatch.delenv("APPLIANCE_HUB_BINARY")
    with pytest.raises(KeyError):
        run_main(root, minimal())
    paths = Paths(str(root))
    assert not paths.params.exists()
    assert not paths.traefik_dropin.exists()


def test_render_flushes_the_files_to_disk(root, monkeypatch):
    paths = Paths(str(root))
    seen = []
    monkeypatch.setattr(P.os, "sync", lambda: seen.append(paths.params.exists() and paths.traefik_dropin.exists()))
    P.render(minimal(), paths)
    assert seen == [True]


def test_stop_timeout_dropin(root):
    _, paths = run_main(root, minimal(traefik={"shutdown_timeout": "45s"}))
    assert paths.traefik_dropin.read_text() == "[Service]\nTimeoutStopSec=60s\n"


def test_durations():
    assert P.duration_s("45s") == 45
    assert P.duration_s("2m") == 120
    assert P.duration_s("1h") == 3600
    assert P.duration_s("1500ms") == 2


def test_stored_only_without_params_does_nothing(root, capsys):
    paths = Paths(str(root))
    assert P.main(["--stored-only"]) == 0
    assert capsys.readouterr().out == ""
    assert not paths.params_error.exists()
    assert not paths.network_file.exists()


def test_stored_only_renders_the_stored_params(root):
    paths = Paths(str(root))
    paths.state_dir.mkdir(parents=True)
    paths.params.write_text(json.dumps(minimal(network={"address": "10.0.0.10/24"})))
    assert P.main(["--stored-only"]) == 0
    assert "Address=10.0.0.10/24" in paths.network_file.read_text()


@pytest.mark.parametrize("key", [AGE_KEY, PQ_AGE_KEY], ids=["x25519", "post-quantum"])
def test_age_key_is_valid(key):
    P.validate(with_git(sops={"age_key": key}))
    # A YAML block scalar adds a newline.
    P.validate(with_git(sops={"age_key": key + "\n"}))


def test_a_key_of_age_keygen_is_valid(age_key):
    # age-keygen 1.4 makes a post-quantum key, unless it gets an option.
    P.validate(with_git(sops={"age_key": age_key.identity}))


@pytest.mark.parametrize(
    "value",
    [
        "",
        AGE_KEY[:-1],
        AGE_KEY + "Q",
        AGE_KEY.lower(),
        AGE_KEY[:-1] + "B",
        " " + AGE_KEY,
        AGE_KEY + " ",
        AGE_KEY + "\n\n",
        "# public key: age1qqqq\n" + AGE_KEY,
        AGE_KEY + "\n" + AGE_KEY,
        "age1" + "q" * 58,
        PQ_AGE_KEY[:-1],
        PQ_AGE_KEY.replace("-PQ-", "-PQ-PQ-"),
    ],
    ids=[
        "empty", "short", "long", "lower-case", "not-bech32", "leading-space", "trailing-space",
        "two-newlines", "comment", "two-keys", "public-key", "short-post-quantum", "unknown-type",
    ],
)
def test_age_key_form_is_checked(value):
    err = refused(with_git(sops={"age_key": value}))
    assert (err.key, err.rule) == ("config.git.sops.age_key", "has an invalid format")


def test_sops_needs_the_age_key():
    assert refused(with_git(sops={})).key == "config.git.sops.age_key"
    assert refused(with_git(sops={"age_key": AGE_KEY, "pgp": "x"})).key == "config.git.sops.pgp"


def test_schema_checks_the_age_key_form():
    validator = jsonschema.Draft202012Validator(json.loads(P.schema_path().read_text()))
    assert list(validator.iter_errors(with_git(sops={"age_key": AGE_KEY}))) == []
    errors = list(validator.iter_errors(with_git(sops={"age_key": AGE_KEY[:-1]})))
    assert [e.validator for e in errors] == ["pattern"]


def test_age_key_is_stored_for_root_only(root, capsys):
    _, paths = run_main(root, with_git(sops={"age_key": AGE_KEY + "\n"}))
    assert paths.sops_age_key.read_text() == AGE_KEY + "\n"
    assert mode(paths.sops_age_key) == 0o600
    assert paths.secrets not in paths.sops_age_key.parents
    assert AGE_KEY not in capsys.readouterr().out
    holders = [f for f in root.rglob("*") if f.is_file() and AGE_KEY in f.read_text()]
    assert sorted(holders) == sorted([paths.params, paths.sops_age_key, paths.user_data])


def test_no_age_key_removes_the_key_file(root):
    paths = Paths(str(root))
    paths.state_dir.mkdir(parents=True)
    paths.sops_age_key.write_text(AGE_KEY + "\n")
    run_main(root, minimal())
    assert not paths.sops_age_key.exists()
