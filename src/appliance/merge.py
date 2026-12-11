from appliance.params import Settings
from appliance.paths import TRAEFIK_CONFIG_DIR
from appliance.static_keys import APPLIANCE_ENTRY_POINT, checked_static, child, drop, find_key, put

APPLIANCE_ADDRESS = "127.0.0.1:9180"
REVISION_PATH = "/appliance/revision"


def _entry_points(merged: dict, grace_s: int) -> None:
    eps = child(merged, "entryPoints")
    has_default = any(ep.get(find_key(ep, "asDefault")) for ep in eps.values())
    for name, ep in eps.items():
        transport = child(ep, "transport", f"entryPoints.{name}.")
        lifecycle = child(transport, "lifeCycle", f"entryPoints.{name}.transport.")
        put(lifecycle, "graceTimeOut", f"{grace_s}s")
        address = str(ep.get(find_key(ep, "address")) or "")
        if not has_default and not address.endswith("/udp"):
            put(ep, "asDefault", True)
    eps[APPLIANCE_ENTRY_POINT] = {"address": APPLIANCE_ADDRESS}


def _otlp(otlp: dict, signal: str) -> dict:
    http = {"endpoint": otlp["endpoint"].rstrip("/") + f"/v1/{signal}"}
    if otlp.get("headers"):
        http["headers"] = dict(otlp["headers"])
    result = {"http": http}
    if otlp.get("resource_attributes"):
        result["resourceAttributes"] = dict(otlp["resource_attributes"])
    return result


def merge_static(author: dict, settings: Settings, edition: str) -> dict:
    merged = checked_static(author, edition)
    _entry_points(merged, settings.shutdown_timeout_s)
    put(child(merged, "providers"), "file", {"directory": f"{TRAEFIK_CONFIG_DIR}/dynamic", "watch": False})
    merged["ping"] = {"entryPoint": APPLIANCE_ENTRY_POINT, "manualRouting": True}
    if edition == "hub":
        hub = child(merged, "hub")
        drop(hub, "token")
        put(hub, "tokenFilePath", f"{TRAEFIK_CONFIG_DIR}/secrets/hub-token")
    if settings.otlp:
        for key, signal in (("metrics", "metrics"), ("log", "logs"), ("accessLog", "logs")):
            put(child(merged, key), "otlp", _otlp(settings.otlp, signal))
        put(child(merged, "experimental"), "otlpLogs", True)
    return merged


def is_static_change(new: dict, live: dict | None) -> bool:
    return live is None or new != live


def appliance_dynamic(
    node: str, version: str, rev: str, pending: str | None, refused: str | None
) -> dict:
    headers = {
        "X-Appliance-Node": node,
        "X-Appliance-Version": version,
        "X-Appliance-Config-Revision": rev,
        "X-Appliance-Config-Pending": pending,
        "X-Appliance-Config-Refused": refused,
    }
    return {
        "http": {
            "middlewares": {
                "appliance": {
                    "headers": {"customResponseHeaders": {k: v for k, v in headers.items() if v}}
                }
            },
            "routers": {
                "appliance-revision": {
                    "entryPoints": [APPLIANCE_ENTRY_POINT],
                    "rule": f"Path(`{REVISION_PATH}`)",
                    "middlewares": ["appliance"],
                    "service": "ping@internal",
                    "observability": {"accessLogs": False, "metrics": False, "tracing": False},
                }
            },
        }
    }
