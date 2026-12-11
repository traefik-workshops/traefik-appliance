import json
from dataclasses import asdict, dataclass, fields

from appliance.files import write_file
from appliance.paths import Paths


@dataclass(frozen=True)
class State:
    processed: str | None = None
    applied: str | None = None
    pending: str | None = None
    refused_rev: str | None = None
    refused_reason: str | None = None
    last_good: str | None = None

    @classmethod
    def load(cls, paths: Paths) -> "State":
        if not paths.state.exists():
            return cls()
        try:
            data = json.loads(paths.state.read_text())
        except ValueError:
            # A power loss can cut the file. Each save happens while live is the applied revision.
            print("appliance-apply: state.json does not decode, so the state starts from the live revision", flush=True)
            live = paths.live.readlink().name if paths.live.is_symlink() else None
            return cls(applied=live, last_good=live)
        return cls(**{f.name: data.get(f.name) for f in fields(cls)})

    def save(self, paths: Paths) -> None:
        write_file(paths.state, json.dumps(asdict(self), indent=2) + "\n", 0o644)
