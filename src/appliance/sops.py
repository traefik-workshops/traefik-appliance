import shutil
import subprocess
from pathlib import Path

SUFFIXES = (".sops.yaml", ".sops.yml")
MARKER = ".sops"
TIMEOUT_S = 30
# sops reads keys from SOPS_* variables, from $HOME and from a key service, and
# it looks for a .sops.yaml file from its working directory up. sops thus gets
# only the key file of the appliance, a home that does not exist, and "/".
NO_HOME = "/nonexistent"
WORKDIR = "/"
DAMAGED = "the MAC or an encrypted value of the file is not correct"
# The exit statuses of cmd/sops/codes. The output of sops does not go to the
# journal, because the appliance cannot be sure that it holds no secret.
REASONS = {
    1: "the file is not a valid SOPS file",
    24: DAMAGED,
    25: DAMAGED,
    51: DAMAGED,
    52: DAMAGED,
    128: "the age key of the appliance cannot decrypt the file",
}


class SopsError(Exception):
    def __init__(self, reason: str) -> None:
        super().__init__(reason)
        self.reason = reason


def _suffix(name: str) -> str | None:
    """Read the suffix without case, as Traefik reads the extension.

    The name .sops.yaml alone is the configuration file of sops.
    """
    for suffix in SUFFIXES:
        if len(name) > len(suffix) and name[-len(suffix) :].lower() == suffix:
            return suffix
    return None


def is_sops_name(name: str) -> bool:
    return _suffix(name) is not None


def plain_name(name: str) -> str:
    cut = len(name) - len(_suffix(name))
    return name[:cut] + name[cut + len(MARKER) :]


def decrypt(path: Path, key_file: Path) -> bytes:
    program = shutil.which("sops")
    if program is None:
        raise SopsError("the sops program is not installed")
    command = [program, "--decrypt", "--input-type", "yaml", "--output-type", "yaml", str(path)]
    env = {"SOPS_AGE_KEY_FILE": str(key_file), "HOME": NO_HOME}
    try:
        result = subprocess.run(
            command,
            env=env,
            cwd=WORKDIR,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            timeout=TIMEOUT_S,
            check=False,
        )
    except subprocess.TimeoutExpired:
        raise SopsError(f"sops did not finish within {TIMEOUT_S} s") from None
    if result.returncode != 0:
        status = result.returncode
        raise SopsError(REASONS.get(status, f"sops cannot decrypt the file (exit status {status})"))
    return result.stdout
