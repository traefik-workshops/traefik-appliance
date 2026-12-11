import os
import shutil
from pathlib import Path


def write_file(
    path: Path,
    content: str,
    mode: int,
    owner: tuple[str, str] | None = None,
    chown: bool = False,
) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    with os.fdopen(fd, "w") as f:
        f.write(content)
    os.chmod(tmp, mode)
    if chown and owner:
        shutil.chown(tmp, owner[0], owner[1])
    os.replace(tmp, path)


def ensure_dir(path: Path, mode: int, owner: tuple[str, str] | None = None, chown: bool = False) -> None:
    path.mkdir(parents=True, exist_ok=True)
    os.chmod(path, mode)
    if chown and owner:
        shutil.chown(path, owner[0], owner[1])


def remove(path: Path) -> None:
    path.unlink(missing_ok=True)
