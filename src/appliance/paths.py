import os
from pathlib import Path

PROBE_URL = "http://127.0.0.1:9180/appliance/revision"
TRAEFIK_CONFIG_DIR = "/etc/traefik"
TRAEFIK_USER = "traefik"
GIT_USER = "appliance-git"


class Paths:
    def __init__(self, root: str | None = None) -> None:
        self.root = Path(root if root is not None else os.environ.get("APPLIANCE_ROOT", "/"))
        self.real = self.root == Path("/")

        state = self.root / "var/lib/appliance"
        self.state_dir = state
        self.params = state / "params.json"
        self.settings = state / "settings.json"
        self.edition = state / "edition"
        self.secrets = state / "secrets"
        self.hub_token = self.secrets / "hub-token"
        self.git_secret = state / "git-secret"
        self.sops_age_key = state / "sops-age-key"
        self.gitsync_env = state / "git-sync.env"
        self.ca_bundle = state / "ca-bundle.pem"
        self.git = state / "git"
        self.git_current = self.git / "current"
        self.git_synced = self.git / ".synced"
        self.snapshots = state / "snapshots"
        self.live = state / "live"
        self.state = state / "state.json"
        self.params_error = state / "params.error"

        self.network_file = self.root / "run/systemd/network/10-appliance.network"
        self.timesyncd_dropin = self.root / "run/systemd/timesyncd.conf.d/appliance.conf"
        self.traefik_dropin = self.root / "run/systemd/system/traefik.service.d/50-appliance.conf"
        self.user_data = self.root / "var/lib/cloud/instance/user-data.txt"
        self.apply_lock = self.root / "run/appliance/apply.lock"
