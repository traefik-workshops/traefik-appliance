from appliance.netcfg import network_unit, timesyncd_dropin


def test_static_network_file():
    network = {
        "address": "10.0.0.10/24",
        "gateway": "10.0.0.1",
        "dns": ["10.0.0.2", "10.0.0.3"],
        "search": ["corp.example", "example.org"],
        "routes": [{"to": "172.16.0.0/12", "via": "10.0.0.254"}],
    }
    assert network_unit(network) == (
        "[Match]\n"
        "Type=ether\n"
        "\n"
        "[Network]\n"
        "Address=10.0.0.10/24\n"
        "Gateway=10.0.0.1\n"
        "DNS=10.0.0.2\n"
        "DNS=10.0.0.3\n"
        "Domains=corp.example example.org\n"
        "\n"
        "[Route]\n"
        "Destination=172.16.0.0/12\n"
        "Gateway=10.0.0.254\n"
    )


def test_dhcp_network_file():
    network = {"dns": ["10.0.0.2"], "search": ["corp.example"]}
    assert network_unit(network) == (
        "[Match]\n"
        "Type=ether\n"
        "\n"
        "[Network]\n"
        "DHCP=ipv4\n"
        "DNS=10.0.0.2\n"
        "Domains=corp.example\n"
    )


def test_no_network_key_uses_dhcp():
    assert "DHCP=ipv4\n" in network_unit(None)


def test_match_can_change():
    assert network_unit(None, match="Name=eth1").startswith("[Match]\nName=eth1\n")


def test_timesyncd_dropin():
    assert timesyncd_dropin(["ntp1.example", "ntp2.example"]) == (
        "[Time]\nNTP=ntp1.example ntp2.example\n"
    )
