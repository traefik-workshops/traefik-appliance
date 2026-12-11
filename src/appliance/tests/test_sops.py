import os
import re

import pytest
import yaml

from appliance import sops as S

PLAIN = "tls:\n  options:\n    modern:\n      minVersion: VersionTLS13\n"
WRONG_KEY = "the age key of the appliance cannot decrypt the file"


def same_yaml(data: bytes, text: str) -> bool:
    """sops writes the YAML again, for example with another indent."""
    return yaml.safe_load(data) == yaml.safe_load(text)


@pytest.mark.parametrize(
    "name,plain",
    [
        ("tls.sops.yaml", "tls.yaml"),
        ("tls.sops.yml", "tls.yml"),
        ("a.b.sops.yaml", "a.b.yaml"),
        ("a.sops.sops.yaml", "a.sops.yaml"),
        ("TLS.SOPS.YAML", "TLS.YAML"),
        ("x.sops.yaml", "x.yaml"),
        # A lower-case \u0130 has two characters, so the cut must not use the lower-case name.
        ("\u0130\u0130.sops.yaml", "\u0130\u0130.yaml"),
        ("\u0130.SOPS.yml", "\u0130.yml"),
    ],
)
def test_sops_names(name, plain):
    # Traefik reads an extension without case, so the appliance reads the name the same way.
    assert S.is_sops_name(name)
    assert S.plain_name(name) == plain


@pytest.mark.parametrize(
    "name",
    [
        "tls.yaml", "sops.yaml", "tls-sops.yaml", "tls.sops.toml", "tls.sops.json", "tls.sops.yaml.bak", "tls.sops",
        # The configuration file of sops.
        ".sops.yaml", ".sops.yml", ".SOPS.YAML",
    ],
)
def test_other_names_are_not_sops_names(name):
    assert not S.is_sops_name(name)


def failure(path, key_file):
    with pytest.raises(S.SopsError) as err:
        S.decrypt(path, key_file)
    return err.value.reason


def encrypted(tmp_path, key, text=PLAIN):
    path = tmp_path / "tls.sops.yaml"
    path.write_text(key.encrypt(text))
    return path


def test_decrypt_gives_the_plaintext(tmp_path, age_key):
    assert same_yaml(S.decrypt(encrypted(tmp_path, age_key), age_key.file), PLAIN)


def test_decrypt_with_another_key_fails(tmp_path, age_key, other_age_key):
    assert failure(encrypted(tmp_path, other_age_key), age_key.file) == WRONG_KEY


def test_decrypt_uses_only_the_key_file(tmp_path, age_key, other_age_key, monkeypatch):
    monkeypatch.setenv("SOPS_AGE_KEY", other_age_key.identity)
    monkeypatch.setenv("SOPS_AGE_KEY_FILE", str(other_age_key.file))
    monkeypatch.setenv("XDG_CONFIG_HOME", str(other_age_key.directory))
    assert failure(encrypted(tmp_path, other_age_key), age_key.file) == WRONG_KEY


def test_decrypt_ignores_a_sops_config_file(tmp_path, age_key, monkeypatch):
    (tmp_path / ".sops.yaml").write_text("creation_rules: [\n")
    monkeypatch.chdir(tmp_path)
    assert same_yaml(S.decrypt(encrypted(tmp_path, age_key), age_key.file), PLAIN)


def test_decrypt_refuses_a_changed_file(tmp_path, age_key):
    text = age_key.encrypt("a: one\nb: two\n")
    path = tmp_path / "x.sops.yaml"
    path.write_text("".join(line for line in text.splitlines(keepends=True) if not line.startswith("b: ")))
    assert failure(path, age_key.file) == "the MAC or an encrypted value of the file is not correct"


def test_decrypt_refuses_a_file_that_is_not_encrypted(tmp_path, age_key):
    path = tmp_path / "x.sops.yaml"
    path.write_text(PLAIN)
    assert failure(path, age_key.file) == "the file is not a valid SOPS file"


def fake_sops(tmp_path, monkeypatch, script):
    """Put a sops program on PATH that runs script. It uses only shell builtins, because sops gets no PATH."""
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    program = bin_dir / "sops"
    program.write_text("#!/bin/sh\n" + script)
    program.chmod(0o755)
    monkeypatch.setenv("PATH", f"{bin_dir}{os.pathsep}{os.environ.get('PATH', '')}")


@pytest.fixture
def files(tmp_path):
    key = tmp_path / "key"
    key.write_text("KEY\n")
    path = tmp_path / "tls.sops.yaml"
    path.write_text("x: ENC[]\n")
    return path, key


def test_decrypt_gives_sops_only_its_arguments_and_the_key_file(tmp_path, monkeypatch, files):
    path, key = files
    fake_sops(
        tmp_path,
        monkeypatch,
        f"export -p > '{tmp_path}/env'\nprintf '%s\\n' \"$@\" > '{tmp_path}/args'\nprintf 'plain\\n'\n",
    )
    for name in ("SOPS_AGE_KEY", "SOPS_AGE_KEY_CMD", "SOPS_KEYSERVICE", "AWS_ACCESS_KEY_ID", "VAULT_TOKEN"):
        monkeypatch.setenv(name, "inherited")
    assert S.decrypt(path, key) == b"plain\n"
    args = (tmp_path / "args").read_text().splitlines()
    assert args == ["--decrypt", "--input-type", "yaml", "--output-type", "yaml", str(path)]
    env = (tmp_path / "env").read_text()
    assert re.search(rf"\bSOPS_AGE_KEY_FILE=[\"']?{re.escape(str(key))}[\"']?$", env, re.MULTILINE)
    assert "inherited" not in env


@pytest.mark.parametrize(
    "status,reason",
    [
        (1, "the file is not a valid SOPS file"),
        (24, "the MAC or an encrypted value of the file is not correct"),
        (25, "the MAC or an encrypted value of the file is not correct"),
        (51, "the MAC or an encrypted value of the file is not correct"),
        (52, "the MAC or an encrypted value of the file is not correct"),
        (128, WRONG_KEY),
        (7, "sops cannot decrypt the file (exit status 7)"),
    ],
)
def test_decrypt_gives_a_reason_without_the_output_of_sops(tmp_path, monkeypatch, files, capfd, status, reason):
    path, key = files
    fake_sops(tmp_path, monkeypatch, f"printf 'SECRET-OUT'\nprintf 'SECRET-ERR' >&2\nexit {status}\n")
    assert failure(path, key) == reason
    out = capfd.readouterr()
    assert "SECRET" not in out.out + out.err


def test_decrypt_stops_a_sops_that_does_not_finish(tmp_path, monkeypatch, files):
    path, key = files
    fake_sops(tmp_path, monkeypatch, "while :; do :; done\n")
    monkeypatch.setattr(S, "TIMEOUT_S", 0.3)
    assert failure(path, key) == "sops did not finish within 0.3 s"


def test_decrypt_needs_the_sops_program(tmp_path, monkeypatch, files):
    path, key = files
    monkeypatch.setenv("PATH", str(tmp_path / "empty"))
    assert failure(path, key) == "the sops program is not installed"
