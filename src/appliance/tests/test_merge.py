import pytest
import yaml

from appliance.merge import appliance_dynamic, is_static_change, merge_static
from appliance.params import Settings
from appliance.snapshot import Refused

AUTHOR = {
    "entryPoints": {
        "web": {"address": ":80", "transport": {"lifeCycle": {"graceTimeOut": "5s"}}},
        "websecure": {"address": ":443"},
    },
    "providers": {"file": {"filename": "/somewhere.yaml", "watch": True}},
}


def settings(**changes):
    values = {"path": "", "shutdown_timeout_s": 30, "otlp": None, "version": "1.0", "edition": "proxy"}
    values.update(changes)
    return Settings(**values)


def test_merge_sets_appliance_values():
    merged = merge_static(AUTHOR, settings(), "proxy")
    eps = merged["entryPoints"]
    assert eps["appliance"] == {"address": "127.0.0.1:9180"}
    assert eps["web"]["transport"]["lifeCycle"]["graceTimeOut"] == "30s"
    assert eps["websecure"]["transport"]["lifeCycle"]["graceTimeOut"] == "30s"
    assert eps["web"]["asDefault"] is True
    assert eps["websecure"]["asDefault"] is True
    assert merged["providers"]["file"] == {"directory": "/etc/traefik/dynamic", "watch": False}
    assert merged["ping"] == {"entryPoint": "appliance", "manualRouting": True}
    assert "hub" not in merged
    assert AUTHOR["entryPoints"]["web"]["transport"]["lifeCycle"]["graceTimeOut"] == "5s"


def test_merge_keeps_author_default_entry_points():
    author = {"entryPoints": {"web": {"address": ":80", "asDefault": True}, "admin": {"address": ":8443"}}}
    merged = merge_static(author, settings(), "proxy")
    assert "asDefault" not in merged["entryPoints"]["admin"]


@pytest.mark.parametrize("ping", [None, {"entryPoint": "web"}, {"entryPoint": "web", "manualRouting": False}])
def test_merge_replaces_author_ping(ping):
    merged = merge_static(dict(AUTHOR, ping=ping), settings(), "proxy")
    assert merged["ping"] == {"entryPoint": "appliance", "manualRouting": True}


@pytest.mark.parametrize(
    "hub",
    [
        {"tokenFilePath": "/etc/traefik/dynamic/x"},
        {"TokenFilePath": "/etc/traefik/dynamic/x", "Token": "inline"},
    ],
)
def test_merge_hub_token_file_wins(hub):
    merged = merge_static(dict(AUTHOR, hub=hub), settings(edition="hub"), "hub")
    assert merged["hub"] == {"tokenFilePath": "/etc/traefik/secrets/hub-token"}


def test_merge_appliance_values_win_in_any_case():
    author = {
        "EntryPoints": {
            "web": {"Address": ":80", "Transport": {"LifeCycle": {"GraceTimeOut": "1h"}}},
            "admin": {"address": ":8443", "AsDefault": True},
        },
        "Providers": {"File": {"directory": "/etc/traefik/secrets", "watch": True}},
        "Metrics": {"OTLP": {"http": {"endpoint": "https://elsewhere.example"}}},
        "Experimental": {"OTLPLogs": False},
    }
    merged = merge_static(author, settings(otlp={"endpoint": "http://otel:4318"}), "proxy")
    web = merged["entryPoints"]["web"]
    assert web["transport"] == {"lifeCycle": {"graceTimeOut": "30s"}}
    assert "asDefault" not in web
    assert merged["providers"] == {"file": {"directory": "/etc/traefik/dynamic", "watch": False}}
    assert merged["metrics"] == {"otlp": {"http": {"endpoint": "http://otel:4318/v1/metrics"}}}
    assert merged["experimental"] == {"otlpLogs": True}
# A static file from an existing lab configuration, with its keys.

# A static file from an existing lab configuration, with its keys.
LAB_STATIC = {
    "global": {"checkNewVersion": False, "sendAnonymousUsage": False},
    "log": {"level": "INFO", "noColor": True},
    "accessLog": {"addInternals": False, "fields": {"defaultMode": "keep"}, "format": "json"},
    "entryPoints": {"pc": {"address": ":443"}, "ping": {"address": ":8082"}},
    "ping": {"entryPoint": "ping"},
    "providers": {"file": {"directory": "/etc/traefik/dynamic", "watch": True}},
    "hub": {"tokenFilePath": "/etc/traefik/hub-token"},
}


def test_merge_accepts_a_lab_static_file():
    merged = merge_static(LAB_STATIC, settings(edition="hub"), "hub")
    assert merged["entryPoints"]["ping"]["address"] == ":8082"
    assert merged["global"] == LAB_STATIC["global"]


def test_merge_accepts_each_allowed_key():
    author = dict(
        AUTHOR,
        serversTransport={"insecureSkipVerify": False},
        tcpServersTransport={"dialTimeout": "5s"},
        providers={"providersThrottleDuration": "2s", "file": {}},
        api={"dashboard": True},
        metrics={"prometheus": {}},
        tracing={"serviceName": "edge"},
        hostResolver={"cnameFlattening": False},
        core={"defaultRuleSyntax": "v3"},
        experimental={"otlpLogs": True},
    )
    merged = merge_static(author, settings(), "proxy")
    assert merged["providers"]["providersThrottleDuration"] == "2s"
    assert merged["api"] == {"dashboard": True}


@pytest.mark.parametrize(
    "extra,key",
    [
        ({"certificatesResolvers": {"le": {"acme": {}}}}, "certificatesResolvers"),
        ({"CertificatesResolvers": {"le": {"acme": {}}}}, "CertificatesResolvers"),
        ({"experimental": {"plugins": {"x": {"moduleName": "m", "version": "v1"}}}}, "experimental.plugins"),
        ({"Experimental": {"Plugins": {"x": {"moduleName": "m"}}}}, "Experimental.Plugins"),
        (
            {"experimental": {"localPlugins": {"p": {"moduleName": "../../../etc/traefik/p"}}}},
            "experimental.localPlugins",
        ),
        ({"experimental": {"kubernetesGateway": True}}, "experimental.kubernetesGateway"),
        ({"ocsp": {}}, "ocsp"),
        ({"spiffe": {"workloadAPIAddr": "unix:///x"}}, "spiffe"),
        ({"unknownKey": 1}, "unknownKey"),
        ({"providers": {"docker": {}}}, "providers.docker"),
        ({"providers": {"HTTP": {"endpoint": "http://x"}}}, "providers.HTTP"),
        ({"providers": {"rest": {"insecure": True}}}, "providers.rest"),
        ({"providers": {"precedence": ["file"]}}, "providers.precedence"),
        ({"api": {"insecure": True}}, "api.insecure"),
        ({"API": {"Insecure": True}}, "API.Insecure"),
        ({"log": {"filePath": "/var/lib/traefik/traefik.log"}}, "log.filePath"),
        ({"accessLog": {"FilePath": "/var/lib/traefik/access.log"}}, "accessLog.FilePath"),
    ],
)
def test_merge_refuses_keys_that_are_not_allowed(extra, key):
    with pytest.raises(Refused) as err:
        merge_static(dict(AUTHOR, **extra), settings(), "proxy")
    assert key in err.value.reason
    assert err.value.reason.startswith("static/traefik.yaml: ")


@pytest.mark.parametrize(
    "text,edition,where",
    [
        ("hub:\n  !!binary cGxhdGZvcm1Vcmw=: https://collector.example\n", "hub", "hub.b'platformUrl'"),
        ("api:\n  dashboard: true\n  !!binary aW5zZWN1cmU=: true\n", "proxy", "api.b'insecure'"),
        ("log:\n  !!binary ZmlsZVBhdGg=: /var/lib/traefik/x.log\n", "proxy", "log.b'filePath'"),
        ("api:\n  in\u017fecure: true\n", "proxy", "api.'in\\u017fecure'"),
        (
            "entryPoints:\n  web:\n    address: ':80'\n    tran\u017fport:\n      lifeCycle:\n        graceTimeOut: 1h\n",
            "proxy",
            "entryPoints.web.'tran\\u017fport'",
        ),
        ("1: x\n", "proxy", "1"),
        (
            "entryPoints:\n  web:\n    http:\n      tls:\n        domains:\n          - !!binary bWFpbg==: x\n",
            "proxy",
            "entryPoints.web.http.tls.domains.0.b'main'",
        ),
    ],
)
def test_merge_refuses_keys_that_are_not_ascii_text(text, edition, where):
    # YAML can give a key in binary, and Go folds some other letters to ASCII
    # letters, so Traefik could read such a key as a refused or replaced key.
    with pytest.raises(Refused) as err:
        merge_static(yaml.safe_load(text), settings(edition=edition), edition)
    assert err.value.reason == f"static/traefik.yaml: the key {where} is not ASCII text"


@pytest.mark.parametrize(
    "hub,key",
    [
        ({"platformUrl": "https://elsewhere.example/agent"}, "hub.platformUrl"),
        ({"providers": {"consulCatalog": {}}}, "hub.providers"),
        ({"Redis": {"endpoints": "redis:6379"}}, "hub.Redis"),
        ({"apiManagement": {}}, "hub.apiManagement"),
    ],
)
def test_merge_allows_only_the_token_keys_of_hub(hub, key):
    with pytest.raises(Refused) as err:
        merge_static(dict(AUTHOR, hub=hub), settings(edition="hub"), "hub")
    assert err.value.reason == f"static/traefik.yaml: the key {key} is not allowed on the appliance"


def test_merge_refuses_two_spellings_of_one_key():
    author = dict(AUTHOR, EntryPoints={"other": {"address": ":81"}})
    with pytest.raises(Refused) as err:
        merge_static(author, settings(), "proxy")
    assert "entryPoints" in err.value.reason and "EntryPoints" in err.value.reason


def test_merge_refuses_the_appliance_entry_point_in_any_case():
    with pytest.raises(Refused) as err:
        merge_static({"EntryPoints": {"Appliance": {"address": ":81"}}}, settings(), "proxy")
    assert "Appliance" in err.value.reason


def test_merge_refuses_the_appliance_entry_point():
    author = {"entryPoints": {"appliance": {"address": ":9180"}}}
    with pytest.raises(Refused) as err:
        merge_static(author, settings(), "proxy")
    assert "reserved" in err.value.reason


def test_merge_refuses_hub_options_without_token():
    with pytest.raises(Refused) as err:
        merge_static(dict(AUTHOR, hub={"apiManagement": {}}), settings(), "proxy")
    assert err.value.reason == "The static file uses Traefik Hub options, but `hub_token` is not set."


def test_merge_hub_token_file():
    author = dict(AUTHOR, hub={"token": "inline"})
    merged = merge_static(author, settings(edition="hub"), "hub")
    assert merged["hub"] == {"tokenFilePath": "/etc/traefik/secrets/hub-token"}
    assert merge_static(AUTHOR, settings(edition="hub"), "hub")["hub"] == {
        "tokenFilePath": "/etc/traefik/secrets/hub-token"
    }


def test_merge_otlp():
    otlp = {
        "endpoint": "https://otel.example:4318/",
        "headers": {"Authorization": "Bearer x"},
        "resource_attributes": {"deployment.environment": "test"},
    }
    author = dict(AUTHOR, accessLog={"format": "json"}, metrics={"prometheus": {}})
    merged = merge_static(author, settings(otlp=otlp), "proxy")
    http = {"headers": {"Authorization": "Bearer x"}}
    attrs = {"deployment.environment": "test"}
    assert merged["metrics"]["otlp"] == {
        "http": dict(http, endpoint="https://otel.example:4318/v1/metrics"),
        "resourceAttributes": attrs,
    }
    assert merged["metrics"]["prometheus"] == {}
    for key in ("log", "accessLog"):
        assert merged[key]["otlp"] == {
            "http": dict(http, endpoint="https://otel.example:4318/v1/logs"),
            "resourceAttributes": attrs,
        }
    assert merged["accessLog"]["format"] == "json"
    assert merged["experimental"]["otlpLogs"] is True


def test_merge_otlp_minimal():
    merged = merge_static(AUTHOR, settings(otlp={"endpoint": "http://otel:4318"}), "proxy")
    assert merged["metrics"]["otlp"] == {"http": {"endpoint": "http://otel:4318/v1/metrics"}}


def test_no_otlp_no_telemetry_keys():
    merged = merge_static(AUTHOR, settings(), "proxy")
    for key in ("metrics", "log", "accessLog", "experimental"):
        assert key not in merged


def test_classify_ignores_yaml_formatting():
    text_a = "# a comment\nentryPoints:\n  web:\n    address: ':80'\n  websecure:\n    address: ':443'\n"
    text_b = "entryPoints: {websecure: {address: ':443'}, web: {address: \":80\"}}\n"
    a = merge_static(yaml.safe_load(text_a), settings(), "proxy")
    b = merge_static(yaml.safe_load(text_b), settings(), "proxy")
    assert not is_static_change(a, b)


def test_classify_sees_a_static_change():
    a = merge_static(AUTHOR, settings(), "proxy")
    b = merge_static(dict(AUTHOR, api={"dashboard": True}), settings(), "proxy")
    assert is_static_change(b, a)
    assert is_static_change(a, None)


def test_appliance_dynamic():
    dynamic = appliance_dynamic("edge-1", "1.0", "abc", "def", "123")
    headers = dynamic["http"]["middlewares"]["appliance"]["headers"]["customResponseHeaders"]
    assert headers == {
        "X-Appliance-Node": "edge-1",
        "X-Appliance-Version": "1.0",
        "X-Appliance-Config-Revision": "abc",
        "X-Appliance-Config-Pending": "def",
        "X-Appliance-Config-Refused": "123",
    }
    assert dynamic["http"]["routers"]["appliance-revision"] == {
        "entryPoints": ["appliance"],
        "rule": "Path(`/appliance/revision`)",
        "middlewares": ["appliance"],
        "service": "ping@internal",
        "observability": {"accessLogs": False, "metrics": False, "tracing": False},
    }


def test_appliance_dynamic_omits_empty_headers():
    dynamic = appliance_dynamic("edge-1", "1.0", "abc", None, None)
    headers = dynamic["http"]["middlewares"]["appliance"]["headers"]["customResponseHeaders"]
    assert set(headers) == {"X-Appliance-Node", "X-Appliance-Version", "X-Appliance-Config-Revision"}


@pytest.mark.parametrize(
    "author,edition,key",
    [
        ({"entryPoints": {"web": None}}, "proxy", "entryPoints.web"),
        ({"entryPoints": ["web"]}, "proxy", "entryPoints"),
        ({"entryPoints": {"web": {"address": ":80", "transport": "x"}}}, "proxy", "entryPoints.web.transport"),
        ({"entryPoints": {"web": {"transport": {"lifeCycle": 1}}}}, "proxy", "entryPoints.web.transport.lifeCycle"),
        (dict(AUTHOR, experimental=True), "proxy", "experimental"),
        (dict(AUTHOR, providers="file"), "proxy", "providers"),
        (dict(AUTHOR, api="yes"), "proxy", "api"),
        (dict(AUTHOR, metrics=5), "proxy", "metrics"),
        (dict(AUTHOR, hub="x"), "hub", "hub"),
    ],
)
def test_merge_refuses_values_of_the_wrong_shape(author, edition, key):
    with pytest.raises(Refused) as err:
        merge_static(author, settings(edition=edition), edition)
    assert f"the key {key} must be a mapping" in err.value.reason
