import argparse
import fcntl
import os
import shutil
import socket
import subprocess
import sys
import time
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Protocol

import yaml

from appliance.files import write_file
from appliance.merge import appliance_dynamic, is_static_change, merge_static
from appliance.params import Settings
from appliance.paths import TRAEFIK_USER, Paths
from appliance.probe import probe_revision
from appliance.snapshot import APPLIANCE_DIR, STATIC_FILE, TMP_PREFIX, Refused, decode, make_snapshot
from appliance.state import State

HOT_TIMEOUT_S = 15
COLD_TIMEOUT_S = 60
POLL_S = 0.5
KEEP_SNAPSHOTS = 5
TRAEFIK_UNIT = "traefik.service"
APPLIANCE_FILE = f"{APPLIANCE_DIR}/appliance.yaml"
MERGED_FILE = "traefik.yaml"


class Host(Protocol):
    def traefik_active(self) -> bool: ...
    def reload_traefik(self) -> None: ...
    def restart_traefik(self) -> None: ...
    def stop_traefik(self) -> None: ...
    def hostname(self) -> str: ...
    def revision(self) -> str | None: ...


class SystemdHost:
    def _systemctl(self, *args: str) -> int:
        return subprocess.run(["systemctl", *args, TRAEFIK_UNIT], check=False).returncode

    def traefik_active(self) -> bool:
        return self._systemctl("is-active", "--quiet") == 0

    def reload_traefik(self) -> None:
        self._systemctl("reload")

    def restart_traefik(self) -> None:
        self._systemctl("restart")

    def stop_traefik(self) -> None:
        self._systemctl("stop")

    def hostname(self) -> str:
        return socket.gethostname()

    def revision(self) -> str | None:
        return probe_revision(1.0)


@dataclass(frozen=True)
class Context:
    paths: Paths
    host: Host
    settings: Settings


def log(message: str) -> None:
    print(f"appliance-apply: {message}", flush=True)


def _rev_of(link: Path) -> str | None:
    try:
        return os.path.basename(os.readlink(link))
    except OSError:
        return None


def _synced(paths: Paths) -> tuple[str, Path] | None:
    if not os.path.lexists(paths.git_current):
        return None
    worktree = Path(os.path.realpath(paths.git_current))
    if worktree.parent != Path(os.path.realpath(paths.git / ".worktrees")):
        log("git/current is not a worktree of git-sync, so it is not read")
        return None
    return worktree.name, worktree


def _switch_live(paths: Paths, rev: str) -> None:
    tmp = paths.state_dir / ".live.tmp"
    tmp.unlink(missing_ok=True)
    os.symlink(f"snapshots/{rev}", tmp)
    # After a power loss, live must not point to files that are not on the disk yet.
    os.sync()
    os.replace(tmp, paths.live)


def _live(paths: Paths) -> str | None:
    rev = _rev_of(paths.live)
    if rev and not (paths.snapshots / rev).is_dir():
        paths.live.unlink()
        return None
    return rev


def _write_appliance_file(ctx: Context, rev: str, state: State) -> None:
    doc = appliance_dynamic(
        ctx.host.hostname(), ctx.settings.version, rev, state.pending, state.refused_rev
    )
    write_file(ctx.paths.snapshots / rev / APPLIANCE_FILE, yaml.safe_dump(doc, sort_keys=False), 0o644)


def _wait_for(host: Host, rev: str, timeout_s: float) -> bool:
    deadline = time.monotonic() + timeout_s
    while host.revision() != rev:
        if time.monotonic() >= deadline:
            return False
        time.sleep(POLL_S)
    return True


def _signal(host: Host) -> None:
    if host.traefik_active():
        host.reload_traefik()
    else:
        host.restart_traefik()


def _merge(ctx: Context, author) -> tuple[dict, str]:
    try:
        merged = merge_static(author, ctx.settings, ctx.settings.edition)
        return merged, yaml.safe_dump(merged)
    except RecursionError:
        raise Refused(f"{STATIC_FILE}: the file is nested too deeply") from None


def _prepare(ctx: Context, state: State, rev: str, worktree: Path) -> dict:
    snap = make_snapshot(worktree, ctx.settings.path, rev, ctx.paths)
    try:
        merged, text = _merge(ctx, decode(snap / STATIC_FILE, STATIC_FILE))
    except Refused:
        if rev not in (_rev_of(ctx.paths.live), state.last_good):
            shutil.rmtree(snap)
        raise
    owner = ("root", TRAEFIK_USER)
    write_file(snap / MERGED_FILE, text, 0o640, owner, ctx.paths.real)
    return merged


def _refuse(ctx: Context, state: State, rev: str, reason: str) -> State:
    state = replace(state, refused_rev=rev, refused_reason=reason)
    live = _rev_of(ctx.paths.live)
    if live:
        _write_appliance_file(ctx, live, state)
        _signal(ctx.host)
    log(f"refused {rev}: {reason}")
    return state


def _applied(state: State, rev: str) -> State:
    log(f"applied {rev}")
    return replace(state, applied=rev, last_good=rev, pending=None)


def _pending(ctx: Context, state: State, rev: str, live: str) -> State:
    state = replace(state, pending=rev)
    _write_appliance_file(ctx, live, state)
    _signal(ctx.host)
    log(f"pending {rev}: the static file changed, so only a new VM applies it")
    return state


def _hot_apply(ctx: Context, state: State, rev: str, live: str) -> State:
    _write_appliance_file(ctx, rev, replace(state, pending=None))
    _switch_live(ctx.paths, rev)
    _signal(ctx.host)
    if _wait_for(ctx.host, rev, HOT_TIMEOUT_S):
        return _applied(state, rev)
    reason = f"Traefik did not load the revision within {HOT_TIMEOUT_S} s"
    state = replace(state, refused_rev=rev, refused_reason=reason)
    _switch_live(ctx.paths, live)
    _write_appliance_file(ctx, live, state)
    _signal(ctx.host)
    log(f"refused {rev}: {reason}; {live} stays live")
    return state


def _cold_apply(ctx: Context, state: State, rev: str) -> State:
    _write_appliance_file(ctx, rev, replace(state, pending=None))
    _switch_live(ctx.paths, rev)
    ctx.host.restart_traefik()
    if _wait_for(ctx.host, rev, COLD_TIMEOUT_S):
        return _applied(state, rev)
    reason = f"Traefik did not load the revision within {COLD_TIMEOUT_S} s"
    state = replace(state, refused_rev=rev, refused_reason=reason)
    good = state.last_good
    if good and (ctx.paths.snapshots / good).is_dir():
        _switch_live(ctx.paths, good)
        _write_appliance_file(ctx, good, state)
        ctx.host.restart_traefik()
        log(f"refused {rev}: {reason}; {good} is live again")
        return state
    ctx.host.stop_traefik()
    ctx.paths.live.unlink(missing_ok=True)
    log(f"refused {rev}: {reason}; there is no good revision, so Traefik stays stopped")
    return state


def _process(ctx: Context, state: State, rev: str, worktree: Path) -> State:
    try:
        merged = _prepare(ctx, state, rev, worktree)
    except Refused as err:
        return _refuse(ctx, state, rev, err.reason)
    live = _live(ctx.paths)
    if live is None:
        return _cold_apply(ctx, state, rev)
    live_static = yaml.safe_load((ctx.paths.snapshots / live / MERGED_FILE).read_text())
    if is_static_change(merged, live_static):
        return _pending(ctx, state, rev, live)
    return _hot_apply(ctx, state, rev, live)


def _start_live(ctx: Context, state: State, live: str) -> None:
    _write_appliance_file(ctx, live, state)
    ctx.host.restart_traefik()
    if _wait_for(ctx.host, live, COLD_TIMEOUT_S):
        log(f"started {live}")
    else:
        log(f"Traefik did not load {live} within {COLD_TIMEOUT_S} s")


def _restore_applied(paths: Paths, state: State) -> str | None:
    """Make live the applied revision again after a run that did not finish."""
    live = _live(paths)
    if live is None or live == state.applied:
        return live
    if state.applied and (paths.snapshots / state.applied).is_dir():
        _switch_live(paths, state.applied)
        log(f"{live} was not confirmed, so {state.applied} is live again")
        return state.applied
    paths.live.unlink()
    log(f"{live} was not confirmed, and there is no applied revision")
    return None


def _fix_secret_modes(paths: Paths) -> None:
    if not paths.secrets.is_dir():
        return
    owner = ("root", TRAEFIK_USER)
    for dirpath, _, filenames in os.walk(paths.secrets):
        os.chmod(dirpath, 0o750)
        if paths.real:
            shutil.chown(dirpath, *owner)
        for name in filenames:
            path = os.path.join(dirpath, name)
            if os.path.islink(path):
                continue
            os.chmod(path, 0o640)
            if paths.real:
                shutil.chown(path, *owner)


def _retain(paths: Paths, state: State) -> None:
    if not paths.snapshots.is_dir():
        return
    # A run that stopped while it made a snapshot left it, maybe with decrypted files.
    for unfinished in paths.snapshots.glob(f"{TMP_PREFIX}*"):
        shutil.rmtree(unfinished)
    snaps = [p for p in paths.snapshots.iterdir() if p.is_dir() and not p.name.startswith(".")]
    snaps.sort(key=lambda p: p.stat().st_mtime_ns, reverse=True)
    keep = {state.last_good, _rev_of(paths.live)} | {p.name for p in snaps[:KEEP_SNAPSHOTS]}
    for snap in snaps:
        if snap.name not in keep:
            shutil.rmtree(snap)


def run(paths: Paths, host: Host, boot: bool = False) -> int:
    if not paths.settings.exists():
        log("there are no valid parameters, so there is nothing to apply")
        return 0
    ctx = Context(paths, host, Settings.load(paths))
    _fix_secret_modes(paths)
    paths.apply_lock.parent.mkdir(parents=True, exist_ok=True)
    with open(paths.apply_lock, "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state = State.load(paths)
        live = _restore_applied(paths, state)
        if live is None:
            state = replace(state, processed=None)
        if live and not host.traefik_active():
            _start_live(ctx, state, live)
        while (synced := _synced(paths)) and synced[0] != state.processed:
            rev, worktree = synced
            try:
                state = replace(_process(ctx, state, rev, worktree), processed=rev)
            except OSError as err:
                state.save(paths)
                log(f"could not process {rev}: {err}; the next run tries again")
                return 1
            state.save(paths)
        state.save(paths)
        _retain(paths, state)
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="appliance-apply")
    parser.add_argument("--boot", action="store_true", help="run once at boot")
    args = parser.parse_args(argv)
    return run(Paths(), SystemdHost(), boot=args.boot)


if __name__ == "__main__":
    sys.exit(main())
