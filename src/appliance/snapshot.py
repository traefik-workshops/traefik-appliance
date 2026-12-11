import os
import re
import shutil
import tomllib
from pathlib import Path

import yaml

from appliance import sops
from appliance.paths import TRAEFIK_USER, Paths

STATIC_FILE = "static/traefik.yaml"
STATIC_DIR = "static"
DYNAMIC_DIR = "dynamic"
PLAIN_MODE = 0o640
TMP_PREFIX = ".tmp-"
# Traefik reads the dynamic files in byte order of their names, and keeps the
# first definition of a name (notes/2026-12-11-dynamic-file-order.md).
APPLIANCE_DIR_NAME = "!appliance"
APPLIANCE_DIR = f"{DYNAMIC_DIR}/{APPLIANCE_DIR_NAME}"
RESERVED_PATHS = ("secrets", "traefik.yaml", APPLIANCE_DIR)
RESERVED_NAMES = {"routers": {"appliance-revision"}, "middlewares": {"appliance"}}
DECODERS = {".yaml": yaml.safe_load, ".yml": yaml.safe_load, ".toml": tomllib.loads}
# A file with a Go template does not decode before Traefik runs the template, so
# the check looks for the reserved names in the text. A reference such as
# appliance@file is allowed.
TEMPLATE_RESERVED = re.compile(
    r"appliance-revision"
    r"|(^|[{,])\s*[\"']?appliance[\"']?\s*[:=]"
    r"|middlewares\s*\.\s*[\"']?appliance[\"']?\s*[\].]",
    re.IGNORECASE | re.MULTILINE,
)


class Refused(Exception):
    def __init__(self, reason: str) -> None:
        super().__init__(reason)
        self.reason = reason


def file_type(name: str) -> str:
    """Give the extension as Traefik reads it: the text after the last dot, in lower case."""
    dot = name.rfind(".")
    return name[dot:].lower() if dot >= 0 else ""


def decode(path: Path, rel: str):
    try:
        return DECODERS[file_type(path.name)](path.read_text())
    except OSError:
        raise
    # A bad value in a tag (!!int foo) or deep nesting gives an error that is not a YAMLError.
    except Exception as err:
        mark = getattr(err, "problem_mark", None)
        where = f" (line {mark.line + 1})" if mark else ""
        raise Refused(f"{rel}: the file does not decode{where}") from None


def _inside(path: str, base: str) -> bool:
    return path == base or path.startswith(base + os.sep)


def _check_link(path: Path, base: str) -> str | None:
    """Give the reason to refuse a symbolic link, or None."""
    if os.path.isabs(os.readlink(path)):
        return "the symbolic link points out of the configuration"
    # The appliance adds secrets and traefik.yaml to the snapshot after the
    # check, so a link to a path that does not exist could point to them later.
    try:
        real = os.path.realpath(path, strict=True)
    except OSError:
        return "the symbolic link points to a path that does not exist"
    # The real path also catches a chain of links whose text stays inside.
    if not _inside(real, base):
        return "the symbolic link points out of the configuration"
    if any(_inside(real, os.path.join(base, rel)) for rel in RESERVED_PATHS):
        return "the symbolic link points to a path that is reserved for the appliance"
    return None


def _check_links(src: Path) -> None:
    base = os.path.realpath(src)
    for dirpath, dirnames, filenames in os.walk(src):
        for name in dirnames + filenames:
            path = Path(dirpath) / name
            error = _check_link(path, base) if path.is_symlink() else None
            if error:
                raise Refused(f"{path.relative_to(src)}: {error}")
    if (src / STATIC_FILE).is_symlink():
        raise Refused(f"{STATIC_FILE}: the static file must not be a symbolic link")


def mappings(node, where: str = "", seen: set[int] | None = None):
    """Give (path, mapping) for each mapping in node. YAML can make a loop of
    nodes, so each node comes once."""
    seen = set() if seen is None else seen
    if id(node) in seen or not isinstance(node, (dict, list)):
        return
    seen.add(id(node))
    if isinstance(node, dict):
        yield where, node
        items = node.items()
    else:
        items = enumerate(node)
    for key, value in items:
        yield from mappings(value, f"{where}{key}.", seen)


def text_key_error(where: str, key) -> str | None:
    """Give the reason to refuse a key that is not ASCII text, or None.

    YAML can give a key in binary, and Go folds some other letters to ASCII
    letters, so Traefik could read such a key as a reserved key.
    """
    if isinstance(key, str) and key.isascii():
        return None
    return f"the key {where}{ascii(key)} is not ASCII text"


def _values(mapping, name: str) -> list:
    """Give each value whose key Traefik reads as name. Traefik ignores the case of these keys."""
    if not isinstance(mapping, dict):
        return []
    return [value for key, value in mapping.items() if str(key).lower() == name]


def _check_dynamic_names(data, rel: str) -> None:
    for where, mapping in mappings(data):
        for key in mapping:
            error = text_key_error(where, key)
            if error:
                raise Refused(f"{rel}: {error}")
    for protocol in ("http", "tcp", "udp"):
        for section in _values(data, protocol):
            for kind, reserved in RESERVED_NAMES.items():
                for names in _values(section, kind):
                    if not isinstance(names, dict):
                        continue
                    for name in names:
                        if str(name).lower() in reserved:
                            raise Refused(f"{rel}: the name {name} is reserved for the appliance")


def _check_not_encrypted(data, rel: str) -> None:
    """Traefik must not get a SOPS file that the appliance did not decrypt, for example through a link."""
    metadata = data.get("sops") if isinstance(data, dict) else None
    if isinstance(metadata, dict) and "mac" in metadata:
        reason = "the file is encrypted with SOPS, but its name does not end in .sops.yaml or .sops.yml"
        raise Refused(f"{rel}: {reason}")


def _dynamic_files(dynamic: Path) -> list[Path]:
    """Give the files that Traefik reads. Traefik goes into each directory, but not into a symbolic link."""
    found = []
    for dirpath, dirnames, filenames in os.walk(dynamic):
        for name in dirnames + filenames:
            path = Path(dirpath) / name
            if file_type(name) in DECODERS and path.is_file():
                found.append(path)
    return sorted(found)


def check_snapshot(src: Path) -> None:
    _check_links(src)
    for rel in RESERVED_PATHS:
        if os.path.lexists(src / rel):
            raise Refused(f"{rel}: the name is reserved for the appliance")
    static = src / STATIC_FILE
    if not static.is_file():
        raise Refused(f"{STATIC_FILE}: the file is missing")
    data = decode(static, STATIC_FILE)
    if not isinstance(data, dict):
        raise Refused(f"{STATIC_FILE}: the file is not a mapping")
    dynamic = src / DYNAMIC_DIR
    if not dynamic.is_dir():
        return
    first = os.fsencode(APPLIANCE_DIR_NAME)
    for name in sorted(os.listdir(dynamic)):
        if os.fsencode(name) <= first:
            reason = f"the names that sort before {APPLIANCE_DIR_NAME} are reserved for the appliance"
            raise Refused(f"{DYNAMIC_DIR}/{name}: {reason}")
    for path in _dynamic_files(dynamic):
        rel = str(path.relative_to(src))
        if path.name.lower() in sops.SUFFIXES:
            reason = "Traefik reads this file; move the configuration file of sops to the root of the repository"
            raise Refused(f"{rel}: {reason}")
        text = path.read_text(errors="replace")
        if "{{" not in text:
            data = decode(path, rel)
            _check_not_encrypted(data, rel)
            _check_dynamic_names(data, rel)
        elif TEMPLATE_RESERVED.search(text):
            raise Refused(f"{rel}: the template uses a name that is reserved for the appliance")


def _sops_files(directory: Path) -> list[Path]:
    """Give the SOPS files in the directory, in the order that Traefik reads them."""
    found = []
    for dirpath, _, filenames in os.walk(directory):
        found += [Path(dirpath) / name for name in filenames if sops.is_sops_name(name)]
    return sorted(found)


def _sops_pairs(base: Path, paths: Paths) -> list[tuple[Path, Path]]:
    """Give (SOPS file, plaintext file) for each SOPS file of the dynamic directory, or refuse the layout."""
    static = _sops_files(base / STATIC_DIR)
    if static:
        raise Refused(f"{static[0].relative_to(base)}: a static file cannot be a SOPS file")
    pairs = []
    for path in _sops_files(base / DYNAMIC_DIR):
        rel = path.relative_to(base)
        plain = path.with_name(sops.plain_name(path.name))
        if path.is_symlink():
            raise Refused(f"{rel}: a SOPS file must not be a symbolic link")
        if os.path.lexists(plain) or any(plain == other for _, other in pairs):
            raise Refused(f"{rel}: the decrypted name {plain.relative_to(base)} already exists")
        pairs.append((path, plain))
    if pairs and not paths.sops_age_key.is_file():
        raise Refused(f"{pairs[0][0].relative_to(base)}: the file is a SOPS file, but the parameters give no age key")
    return pairs


def _write_plain(path: Path, data: bytes, paths: Paths) -> None:
    """Only Traefik and root read the plaintext."""
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(data)
    if paths.real:
        shutil.chown(path, "root", TRAEFIK_USER)
    os.chmod(path, PLAIN_MODE)


def _decrypt_sops_files(base: Path, paths: Paths) -> None:
    """Replace each SOPS file of the dynamic directory with its plaintext (notes/2026-12-11-sops.md)."""
    for path, plain in _sops_pairs(base, paths):
        try:
            data = sops.decrypt(path, paths.sops_age_key)
        except sops.SopsError as err:
            raise Refused(f"{path.relative_to(base)}: {err.reason}") from None
        _write_plain(plain, data, paths)
        path.unlink()


def _normalize_modes(base: Path) -> None:
    for dirpath, dirnames, filenames in os.walk(base):
        os.chmod(dirpath, 0o755)
        for name in filenames:
            path = os.path.join(dirpath, name)
            if not os.path.islink(path):
                os.chmod(path, 0o644)


def make_snapshot(worktree: Path, subpath: str, rev: str, paths: Paths) -> Path:
    dest = paths.snapshots / rev
    if dest.is_dir():
        return dest
    src = worktree / subpath if subpath else worktree
    if not src.is_dir() or not _inside(str(src.resolve()), str(worktree.resolve())):
        raise Refused(f"{subpath or '.'}: the path is not in the repository")
    paths.snapshots.mkdir(parents=True, exist_ok=True)
    tmp = paths.snapshots / f"{TMP_PREFIX}{rev}"
    shutil.rmtree(tmp, ignore_errors=True)
    try:
        shutil.copytree(src, tmp, symlinks=True, ignore=shutil.ignore_patterns(".git"))
        # The link check comes before sops reads a file, and the plaintext gets its mode after the others.
        _check_links(tmp)
        _normalize_modes(tmp)
        _decrypt_sops_files(tmp, paths)
        check_snapshot(tmp)
        os.symlink(paths.secrets, tmp / "secrets")
        os.rename(tmp, dest)
    except BaseException:
        shutil.rmtree(tmp, ignore_errors=True)
        raise
    return dest
