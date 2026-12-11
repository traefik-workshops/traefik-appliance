import shutil
import subprocess
from pathlib import Path

import pytest

TOOLS = ("sops", "age-keygen")


class AgeKey:
    """A throwaway age key that a test makes, and the sops command that encrypts for it."""

    def __init__(self, directory: Path) -> None:
        self.directory = directory
        self.file = directory / "key.txt"
        subprocess.run(["age-keygen", "-o", str(self.file)], check=True, capture_output=True)
        lines = self.file.read_text().splitlines()
        self.identity = next(line for line in lines if line.startswith("AGE-SECRET-KEY-"))
        self.recipient = subprocess.run(
            ["age-keygen", "-y", str(self.file)], check=True, capture_output=True, text=True
        ).stdout.strip()

    def encrypt(self, text: str) -> str:
        plain = self.directory / "plain.yaml"
        plain.write_text(text)
        command = [
            "sops", "--encrypt", "--age", self.recipient,
            "--input-type", "yaml", "--output-type", "yaml", str(plain),
        ]
        result = subprocess.run(command, check=True, capture_output=True, text=True, cwd=self.directory)
        plain.unlink()
        return result.stdout


@pytest.fixture
def make_age_key(tmp_path_factory):
    missing = [tool for tool in TOOLS if shutil.which(tool) is None]
    if missing:
        pytest.skip(f"not installed: {', '.join(missing)}")
    return lambda: AgeKey(tmp_path_factory.mktemp("age"))


@pytest.fixture
def age_key(make_age_key):
    return make_age_key()


@pytest.fixture
def other_age_key(make_age_key):
    return make_age_key()
