import argparse
import copy
import ipaddress
import json
import math
import os
import re
import subprocess
import sys
from dataclasses import asdict, dataclass
from pathlib import Path, PurePosixPath

import jsonschema
import yaml

from appliance.files import ensure_dir, remove, write_file
from appliance.netcfg import network_unit, timesyncd_dropin
from appliance.paths import GIT_USER, TRAEFIK_CONFIG_DIR, TRAEFIK_USER, Paths

SCHEMA_NAME = "traefik-appliance.v1.json"
DURATION = re.compile(r"^([0-9]+)(ms|s|m|h)$")
DURATION_FACTOR = {"ms": 0.001, "s": 1, "m": 60, "h": 3600}
SSH_URL = re.compile(r"^(ssh://|[A-Za-z0-9._-]+@[A-Za-z0-9.-]+:)")
URL_FORMS = re.compile(r"^(https://|http://|git://|file://|ssh://|[A-Za-z0-9._-]+@[A-Za-z0-9.-]+:)")
GIT_USERNAME = "appliance"
# The Bech32 form of an age identity: post-quantum (PQ-, the default of
# age-keygen 1.4) or X25519. Each holds 32 bytes. A YAML block scalar adds one newline.
AGE_KEY = re.compile(r"AGE-SECRET-KEY-(PQ-)?1[QPZRY9X8GF2TVDW0S3JN54KHCE6MUA7L]{58}\n?")


class ParamsError(Exception):
    """The message names the key and the rule. It never holds a value."""

    def __init__(self, key: str, rule: str) -> None:
        super().__init__(f"{key}: {rule}")
        self.key = key
        self.rule = rule


@dataclass(frozen=True)
class Settings:
    path: str
    shutdown_timeout_s: int
    otlp: dict | None
    version: str
    edition: str

    def to_json(self) -> str:
        return json.dumps(asdict(self), indent=2) + "\n"

    @classmethod
    def load(cls, paths: Paths) -> "Settings":
        return cls(**json.loads(paths.settings.read_text()))


def duration_s(value: str) -> int:
    number, unit = DURATION.match(value).groups()
    return math.ceil(int(number) * DURATION_FACTOR[unit])


def schema_path() -> Path:
    env = os.environ.get("APPLIANCE_SCHEMA")
    if env:
        return Path(env)
    packaged = Path(__file__).with_name(SCHEMA_NAME)
    if packaged.exists():
        return packaged
    return Path(__file__).resolve().parents[2] / "schema" / SCHEMA_NAME


def load_user_data(text: str | bytes) -> dict:
    try:
        doc = yaml.safe_load(text)
    except Exception:
        raise ParamsError("user-data", "is not valid YAML") from None
    if not isinstance(doc, dict) or "traefik_appliance" not in doc:
        raise ParamsError("traefik_appliance", "is required")
    params = doc["traefik_appliance"]
    if not isinstance(params, dict):
        raise ParamsError("traefik_appliance", "must be a mapping")
    return params


def _key(path) -> str:
    return ".".join(str(p) for p in path) or "traefik_appliance"


def _schema_error(error: jsonschema.ValidationError) -> ParamsError:
    path = list(error.absolute_path)
    rule = {
        "const": "unknown value",
        "enum": "unknown value",
        "pattern": "has an invalid format",
        "minLength": "must not be empty",
    }.get(error.validator)
    if error.validator == "additionalProperties":
        allowed = set(error.schema.get("properties", {}))
        unknown = sorted(str(k) for k in error.instance if k not in allowed)
        return ParamsError(_key(path + unknown[:1]), "unknown key")
    if error.validator == "required":
        missing = [k for k in error.validator_value if k not in error.instance]
        return ParamsError(_key(path + missing[:1]), "is required")
    if error.validator == "type":
        rule = f"must be of type {error.validator_value}"
    return ParamsError(_key(path), rule or f"fails the rule {error.validator}")


def _check_version(params: dict) -> None:
    if "version" not in params:
        raise ParamsError("version", "is required")
    version = params["version"]
    if type(version) is not int or version != 1:
        raise ParamsError("version", "unknown version")


def _check_schema(params: dict) -> None:
    schema = json.loads(schema_path().read_text())
    validator = jsonschema.Draft202012Validator(schema)
    errors = sorted(validator.iter_errors(params), key=lambda e: [str(p) for p in e.absolute_path])
    if errors:
        raise _schema_error(errors[0])


def _check_git(git: dict) -> None:
    url = git["url"]
    if not URL_FORMS.match(url):
        raise ParamsError("config.git.url", "unknown URL form")
    path = PurePosixPath(git.get("path", ""))
    if path.is_absolute() or ".." in path.parts:
        raise ParamsError("config.git.path", "must be a relative path inside the repository")
    auth = git.get("auth") or {}
    if "token" in auth and "ssh_key" in auth:
        raise ParamsError("config.git.auth", "token and ssh_key cannot be used together")
    if "token" in auth and not url.startswith("https://"):
        raise ParamsError("config.git.auth.token", "needs an https:// URL")
    if "ssh_key" in auth:
        if not SSH_URL.match(url):
            raise ParamsError("config.git.auth.ssh_key", "needs an SSH URL")
        if "known_hosts" not in auth:
            raise ParamsError("config.git.auth.known_hosts", "is required with ssh_key")


def _check_sops(git: dict) -> None:
    # In Python, the $ of the schema pattern also matches before a last newline.
    if "sops" in git and not AGE_KEY.fullmatch(git["sops"]["age_key"]):
        raise ParamsError("config.git.sops.age_key", "has an invalid format")


def _check_ip(key: str, value: str, kind) -> None:
    try:
        kind(value)
    except ValueError:
        raise ParamsError(key, "is not a valid address") from None


def _check_network(network: dict) -> None:
    if "address" in network:
        if "/" not in network["address"]:
            raise ParamsError("network.address", "needs a prefix length")
        _check_ip("network.address", network["address"], ipaddress.ip_interface)
    if "gateway" in network:
        _check_ip("network.gateway", network["gateway"], ipaddress.ip_address)
    for i, server in enumerate(network.get("dns", [])):
        _check_ip(f"network.dns.{i}", server, ipaddress.ip_address)
    for i, route in enumerate(network.get("routes", [])):
        _check_ip(f"network.routes.{i}.to", route["to"], ipaddress.ip_network)
        _check_ip(f"network.routes.{i}.via", route["via"], ipaddress.ip_address)


def validate(params: dict) -> None:
    if not isinstance(params, dict):
        raise ParamsError("traefik_appliance", "must be a mapping")
    _check_version(params)
    _check_schema(params)
    _check_git(params["config"]["git"])
    _check_sops(params["config"]["git"])
    _check_network(params.get("network", {}))


def with_defaults(params: dict) -> dict:
    resolved = copy.deepcopy(params)
    git = resolved["config"]["git"]
    git.setdefault("ref", None)
    path = str(PurePosixPath(git.get("path", ""))).strip("/")
    git["path"] = "" if path == "." else path
    git.setdefault("period", "60s")
    resolved.setdefault("traefik", {}).setdefault("shutdown_timeout", "30s")
    return resolved


def _env_line(name: str, value: str) -> str:
    escaped = value.replace("\\", "\\\\").replace('"', '\\"')
    return f'{name}="{escaped}"\n'


def _gitsync_env(git: dict, proxy: dict | None, paths: Paths) -> str:
    lines = [_env_line("GITSYNC_REPO", git["url"]), _env_line("GITSYNC_PERIOD", git["period"])]
    if git["ref"]:
        lines.append(_env_line("GITSYNC_REF", git["ref"]))
    auth = git.get("auth") or {}
    if "token" in auth:
        lines.append(_env_line("GITSYNC_USERNAME", GIT_USERNAME))
        lines.append(_env_line("GITSYNC_PASSWORD_FILE", str(paths.git_secret / "token")))
    if "ssh_key" in auth:
        lines.append(_env_line("GITSYNC_SSH_KEY_FILE", str(paths.git_secret / "ssh")))
        lines.append(_env_line("GITSYNC_SSH_KNOWN_HOSTS_FILE", str(paths.git_secret / "known_hosts")))
    if proxy:
        for name in ("HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy"):
            lines.append(_env_line(name, proxy["url"]))
        if proxy.get("no_proxy"):
            for name in ("NO_PROXY", "no_proxy"):
                lines.append(_env_line(name, ",".join(proxy["no_proxy"])))
    return "".join(lines)


def _with_newline(text: str) -> str:
    return text if text.endswith("\n") else text + "\n"


def _write_git_secrets(auth: dict, paths: Paths) -> None:
    owner = ("root", GIT_USER)
    ensure_dir(paths.git_secret, 0o750, owner, paths.real)
    files = {
        "token": auth.get("token"),
        "ssh": auth.get("ssh_key") and _with_newline(auth["ssh_key"]),
        "known_hosts": auth.get("known_hosts") and _with_newline(auth["known_hosts"]),
    }
    for name, content in files.items():
        if content:
            write_file(paths.git_secret / name, content, 0o640, owner, paths.real)
        else:
            remove(paths.git_secret / name)


def _write_age_key(sops: dict | None, paths: Paths) -> None:
    """Only root reads the key: Traefik must not read it, and git-sync does not need it."""
    if sops:
        write_file(paths.sops_age_key, _with_newline(sops["age_key"]), 0o600)
    else:
        remove(paths.sops_age_key)


def _write_ca_bundle(paths: Paths, system_ca: Path | None, extra: str | None) -> None:
    content = _with_newline(system_ca.read_text()) if system_ca and system_ca.exists() else ""
    if extra:
        content += _with_newline(extra)
    write_file(paths.ca_bundle, content, 0o644)


def render(
    params: dict,
    paths: Paths,
    *,
    system_ca: Path | None = None,
    version: str = "",
    net_match: str = "Type=ether",
    hub_binary: str = "",
) -> Settings:
    resolved = with_defaults(params)
    git = resolved["config"]["git"]
    hub_token = resolved["traefik"].get("hub_token")
    timeout_s = duration_s(resolved["traefik"]["shutdown_timeout"])
    settings = Settings(
        path=git["path"],
        shutdown_timeout_s=timeout_s,
        otlp=resolved.get("otlp"),
        version=version,
        edition="hub" if hub_token else "proxy",
    )
    traefik_owner = ("root", TRAEFIK_USER)

    write_file(paths.params, json.dumps(params, indent=2) + "\n", 0o600)
    write_file(paths.settings, settings.to_json(), 0o600)
    ensure_dir(paths.secrets, 0o750, traefik_owner, paths.real)
    if hub_token:
        write_file(paths.hub_token, hub_token, 0o640, traefik_owner, paths.real)
    else:
        remove(paths.hub_token)
    _write_git_secrets(git.get("auth") or {}, paths)
    _write_age_key(git.get("sops"), paths)
    write_file(paths.gitsync_env, _gitsync_env(git, resolved.get("proxy"), paths), 0o600)
    _write_ca_bundle(paths, system_ca, resolved.get("ca_bundle"))
    write_file(paths.network_file, network_unit(resolved.get("network"), net_match), 0o644)
    if resolved.get("ntp"):
        write_file(paths.timesyncd_dropin, timesyncd_dropin(resolved["ntp"]), 0o644)
    else:
        remove(paths.timesyncd_dropin)
    dropin = f"[Service]\nTimeoutStopSec={timeout_s + 15}s\n"
    if hub_token:
        dropin += f"ExecStart=\nExecStart={hub_binary} --configFile={TRAEFIK_CONFIG_DIR}/traefik.yaml\n"
    write_file(paths.traefik_dropin, dropin, 0o644)
    # Each later boot reads params.json first. A power cut must not leave it empty.
    os.sync()
    return settings


def _read_params(paths: Paths) -> dict:
    if paths.params.exists():
        try:
            return json.loads(paths.params.read_text())
        except json.JSONDecodeError:
            raise ParamsError("params.json", "is not valid JSON") from None
    if not paths.user_data.exists():
        raise ParamsError("user-data", "is missing")
    return load_user_data(paths.user_data.read_bytes())


def _reload_services() -> None:
    subprocess.run(["systemctl", "daemon-reload"], check=True)
    subprocess.run(["systemctl", "try-restart", "systemd-timesyncd.service"], check=False)
    if subprocess.run(["systemctl", "is-active", "--quiet", "systemd-networkd.service"]).returncode == 0:
        subprocess.run(["networkctl", "reload"], check=False)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="appliance-params")
    parser.add_argument(
        "--stored-only", action="store_true", help="use only the stored parameters, if there are any"
    )
    args = parser.parse_args(argv)
    paths = Paths()
    if args.stored_only and not paths.params.exists():
        return 0
    system_ca = Path(os.environ["APPLIANCE_SYSTEM_CA"]) if os.environ.get("APPLIANCE_SYSTEM_CA") else None
    try:
        params = _read_params(paths)
        validate(params)
    except ParamsError as err:
        _write_ca_bundle(paths, system_ca, None)
        write_file(paths.params_error, f"{err}\n", 0o644)
        print(f"appliance: invalid parameters: {err}", flush=True)
        return 0
    render(
        params,
        paths,
        system_ca=system_ca,
        version=os.environ.get("APPLIANCE_VERSION", ""),
        net_match=os.environ.get("APPLIANCE_NET_MATCH", "Type=ether"),
        hub_binary=os.environ.get("APPLIANCE_HUB_BINARY", ""),
    )
    remove(paths.params_error)
    if paths.real:
        _reload_services()
    print("appliance: parameters applied", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
