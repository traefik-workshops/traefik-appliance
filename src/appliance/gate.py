import argparse
import subprocess
import sys
import time

from appliance.probe import probe_revision

TABLE = "inet appliance"
CHAIN = "gate"
RULES = {
    "open": ["accept"],
    "closed": ["meta l4proto tcp reject with tcp reset", "drop"],
}
INTERVAL_S = 1.0
PROBE_TIMEOUT_S = 1.0


class Gate:
    def __init__(self, open_after: int = 3, close_after: int = 3) -> None:
        self.open_after = open_after
        self.close_after = close_after
        self.state = "closed"
        self.good = 0
        self.bad = 0

    def observe(self, ok: bool) -> str | None:
        if ok:
            self.good, self.bad = self.good + 1, 0
            if self.state == "closed" and self.good >= self.open_after:
                self.state = "open"
                return "open"
        else:
            self.good, self.bad = 0, self.bad + 1
            if self.state == "open" and self.bad >= self.close_after:
                self.state = "closed"
                return "close"
        return None


def nft_script(state: str) -> str:
    lines = [f"flush chain {TABLE} {CHAIN}"]
    lines += [f"add rule {TABLE} {CHAIN} {rule}" for rule in RULES[state]]
    return "\n".join(lines) + "\n"


def write_rules(state: str) -> None:
    subprocess.run(["nft", "-f", "-"], input=nft_script(state), text=True, check=True)


def apply_state(state: str) -> None:
    write_rules(state)
    print(f"appliance-gate: {state}", flush=True)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="appliance-gate")
    parser.add_argument("--close", action="store_true", help="close the gate and exit")
    if parser.parse_args(argv).close:
        apply_state("closed")
        return 0
    gate = Gate()
    apply_state(gate.state)
    next_tick = time.monotonic()
    while True:
        ok = probe_revision(PROBE_TIMEOUT_S) is not None
        if gate.observe(ok):
            apply_state(gate.state)
        else:
            # A reload of nftables.service writes the gate chain again, closed.
            write_rules(gate.state)
        next_tick += INTERVAL_S
        time.sleep(max(0.0, next_tick - time.monotonic()))


if __name__ == "__main__":
    sys.exit(main())
