"""The keys that the static file from Git can use (design section 8.4).

Traefik reads static keys without case, so each check compares keys in lower case.
"""

import copy

from appliance.snapshot import STATIC_FILE, Refused, mappings, text_key_error

APPLIANCE_ENTRY_POINT = "appliance"
HUB_WITHOUT_TOKEN = "The static file uses Traefik Hub options, but `hub_token` is not set."
TOP_LEVEL = (
    "global",
    "serversTransport",
    "tcpServersTransport",
    "entryPoints",
    "providers",
    "api",
    "metrics",
    "ping",
    "log",
    "accessLog",
    "tracing",
    "hostResolver",
    "core",
    "hub",
    "experimental",
)
# The appliance replaces both hub keys. Allow another hub key only after a
# review: hub.platformUrl, for example, sends the Hub token to a server.
ONLY_CHILDREN = {
    "providers": ("providersThrottleDuration", "file"),
    "experimental": ("otlpLogs",),
    "hub": ("token", "tokenFilePath"),
}
REFUSED_CHILDREN = {
    "api": ("insecure",),
    "log": ("filePath",),
    "accessLog": ("filePath",),
}


def refuse(message: str) -> None:
    raise Refused(f"{STATIC_FILE}: {message}")


def find_key(mapping: dict, name: str):
    """Give the key of mapping that Traefik reads as name, or None."""
    for key in mapping:
        if str(key).lower() == name.lower():
            return key
    return None


def child(mapping: dict, name: str, where: str = "") -> dict:
    """Give mapping[name] as a mapping, and store it under the spelling name."""
    key = find_key(mapping, name)
    value = mapping.pop(key) if key is not None else None
    if value is None:
        value = {}
    if not isinstance(value, dict):
        refuse(f"the key {where}{key} must be a mapping")
    mapping[name] = value
    return value


def drop(mapping: dict, name: str) -> None:
    """Remove name in each spelling."""
    key = find_key(mapping, name)
    if key is not None:
        del mapping[key]


def put(mapping: dict, name: str, value) -> None:
    """Set mapping[name], and remove each other spelling of name."""
    drop(mapping, name)
    mapping[name] = value


def _lower(names) -> set[str]:
    return {name.lower() for name in names}


def _check_keys(author: dict) -> None:
    for where, mapping in mappings(author):
        spellings: dict[str, str] = {}
        for key in mapping:
            error = text_key_error(where, key)
            if error:
                refuse(error)
            folded = key.lower()
            if folded in spellings:
                refuse(f"the keys {where}{spellings[folded]} and {where}{key} are the same key for Traefik")
            spellings[folded] = key


def _check_children(name: str, written, value: dict) -> None:
    only = ONLY_CHILDREN.get(name)
    refused = _lower(REFUSED_CHILDREN.get(name, ()))
    for key in value:
        folded = str(key).lower()
        if (only is not None and folded not in _lower(only)) or folded in refused:
            refuse(f"the key {written}.{key} is not allowed on the appliance")


def _check_entry_points(written, value: dict) -> None:
    for name, entry_point in value.items():
        if str(name).lower() == APPLIANCE_ENTRY_POINT:
            refuse(f"the entry point name {name} is reserved for the appliance")
        if not isinstance(entry_point, dict):
            refuse(f"the key {written}.{name} must be a mapping")


def checked_static(author: dict, edition: str) -> dict:
    """Give a copy of the static file with the allowed keys in their Traefik spelling."""
    _check_keys(author)
    canonical = {name.lower(): name for name in TOP_LEVEL}
    doc = {}
    for key, value in author.items():
        name = canonical.get(str(key).lower())
        if name is None:
            refuse(f"the key {key} is not allowed on the appliance")
        if name == "hub" and edition != "hub":
            raise Refused(HUB_WITHOUT_TOKEN)
        # Each top-level key of Traefik is a mapping. Traefik ignores a key whose value is null.
        if value is not None and not isinstance(value, dict):
            refuse(f"the key {key} must be a mapping")
        if isinstance(value, dict):
            _check_children(name, key, value)
            if name == "entryPoints":
                _check_entry_points(key, value)
        doc[name] = copy.deepcopy(value)
    return doc
