def network_unit(network: dict | None, match: str = "Type=ether") -> str:
    network = network or {}
    lines = ["[Match]", match, "", "[Network]"]
    if network.get("address"):
        lines.append(f"Address={network['address']}")
        if network.get("gateway"):
            lines.append(f"Gateway={network['gateway']}")
    else:
        lines.append("DHCP=ipv4")
    lines += [f"DNS={server}" for server in network.get("dns", [])]
    if network.get("search"):
        lines.append("Domains=" + " ".join(network["search"]))
    for route in network.get("routes", []):
        lines += ["", "[Route]", f"Destination={route['to']}", f"Gateway={route['via']}"]
    return "\n".join(lines) + "\n"


def timesyncd_dropin(servers: list[str]) -> str:
    return "[Time]\nNTP=" + " ".join(servers) + "\n"
