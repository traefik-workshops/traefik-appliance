import os
import shutil

import pytest

from appliance.paths import Paths
from appliance.snapshot import Refused, check_snapshot, make_snapshot

STATIC = "entryPoints:\n  web:\n    address: ':80'\n"
DYNAMIC = (
    "http:\n  routers:\n    app:\n      rule: PathPrefix(`/`)\n      service: app\n"
    "  services:\n    app:\n      loadBalancer:\n        servers:\n          - url: http://backend\n"
)


def write(base, rel, text):
    path = base / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    return path


@pytest.fixture
def paths(tmp_path):
    return Paths(str(tmp_path / "root"))


@pytest.fixture
def worktree(tmp_path):
    tree = tmp_path / "worktree"
    write(tree, ".git", "gitdir: /elsewhere\n")
    write(tree, "site/static/traefik.yaml", STATIC)
    write(tree, "site/dynamic/app.yaml", DYNAMIC)
    write(tree, "site/dynamic/more/extra.toml", "[http.services.x.loadBalancer]\n")
    write(tree, "site/certs/a.pem", "CERT")
    return tree


def refusal(fn, *args):
    with pytest.raises(Refused) as err:
        fn(*args)
    return err.value.reason


def test_snapshot_copies_and_links_secrets(worktree, paths):
    snap = make_snapshot(worktree, "site", "rev1", paths)
    assert snap == paths.snapshots / "rev1"
    assert (snap / "static/traefik.yaml").read_text() == STATIC
    assert (snap / "dynamic/more/extra.toml").exists()
    assert (snap / "certs/a.pem").read_text() == "CERT"
    assert os.readlink(snap / "secrets") == str(paths.secrets)
    assert [p.name for p in paths.snapshots.iterdir()] == ["rev1"]


def test_snapshot_of_the_repository_root_skips_git(worktree, paths):
    write(worktree, "static/traefik.yaml", STATIC)
    snap = make_snapshot(worktree, "", "rev1", paths)
    assert not (snap / ".git").exists()
    assert (snap / "site/static/traefik.yaml").exists()


def test_snapshot_is_reused(worktree, paths):
    first = make_snapshot(worktree, "site", "rev1", paths)
    (first / "marker").write_text("x")
    assert make_snapshot(worktree, "site", "rev1", paths) == first
    assert (first / "marker").exists()


def test_snapshot_refuses_missing_path(worktree, paths):
    assert "nope" in refusal(make_snapshot, worktree, "nope", "rev1", paths)
    assert not paths.snapshots.exists() or not any(paths.snapshots.iterdir())


def test_snapshot_refuses_link_out(worktree, paths):
    os.symlink("../../outside", worktree / "site/dynamic/link.yaml")
    reason = refusal(make_snapshot, worktree, "site", "rev1", paths)
    assert "dynamic/link.yaml" in reason
    assert not any(paths.snapshots.iterdir())


def test_snapshot_refuses_absolute_link(worktree, paths):
    os.symlink("/etc/passwd", worktree / "site/certs/b.pem")
    assert "certs/b.pem" in refusal(make_snapshot, worktree, "site", "rev1", paths)


def test_snapshot_accepts_link_inside(worktree, paths):
    os.symlink("../certs/a.pem", worktree / "site/dynamic/a.pem")
    snap = make_snapshot(worktree, "site", "rev1", paths)
    assert (snap / "dynamic/a.pem").read_text() == "CERT"


def chain_out(worktree):
    """Make a/b/c/d/e/f/up a link to the site, so that the text of a later link stays inside."""
    deep = worktree / "site/a/b/c/d/e/f"
    deep.mkdir(parents=True)
    os.symlink("../../../../../..", deep / "up")
    write(worktree, "secret.json", '{"hub_token": "secret"}')
    return "a/b/c/d/e/f/up/../secret.json"


def test_snapshot_refuses_a_chain_of_links_out_for_the_static_file(worktree, paths):
    target = chain_out(worktree)
    os.unlink(worktree / "site/static/traefik.yaml")
    os.symlink("../" + target, worktree / "site/static/traefik.yaml")
    assert (worktree / "site/static/traefik.yaml").read_text() == '{"hub_token": "secret"}'
    reason = refusal(make_snapshot, worktree, "site", "rev1", paths)
    assert reason.startswith("static/traefik.yaml: ") and "link" in reason


def test_snapshot_refuses_a_chain_of_links_out_for_the_dynamic_directory(worktree, paths):
    chain_out(worktree)
    os.symlink("a/b/c/d/e/f/up/..", worktree / "site/dyn")
    reason = refusal(make_snapshot, worktree, "site", "rev1", paths)
    assert reason.startswith("dyn: ") and "link" in reason


def test_snapshot_refuses_a_static_file_that_is_a_link(worktree, paths):
    os.rename(worktree / "site/static/traefik.yaml", worktree / "site/static/real.yaml")
    os.symlink("real.yaml", worktree / "site/static/traefik.yaml")
    reason = refusal(make_snapshot, worktree, "site", "rev1", paths)
    assert reason.startswith("static/traefik.yaml: ") and "link" in reason


RESERVED = [
    ("dynamic/!appliance/x.yaml", "http: {}\n"),
    ("secrets/key.pem", "KEY"),
    ("traefik.yaml", STATIC),
    ("dynamic/mw.yaml", "http:\n  middlewares:\n    appliance:\n      headers: {}\n"),
    ("dynamic/r.yaml", "http:\n  routers:\n    appliance-revision:\n      rule: Path(`/`)\n      service: x\n"),
    ("dynamic/r.toml", '[tcp.routers.appliance-revision]\nrule = "HostSNI(`*`)"\n'),
]


@pytest.mark.parametrize("rel,text", RESERVED)
def test_snapshot_refuses_each_reserved_name(worktree, rel, text):
    write(worktree, "site/" + rel, text)
    assert "reserved" in refusal(check_snapshot, worktree / "site")


def test_snapshot_skips_parse_for_templates(worktree):
    write(worktree, "site/dynamic/tpl.yaml", "http:\n{{ range $i := until 2 }}\n  bad: [\n{{ end }}\n")
    check_snapshot(worktree / "site")


def test_snapshot_refuses_bad_yaml(worktree):
    write(worktree, "site/dynamic/sub/bad.yml", "http:\n  routers: [\n")
    reason = refusal(check_snapshot, worktree / "site")
    assert "dynamic/sub/bad.yml" in reason


def test_snapshot_refuses_bad_toml(worktree):
    write(worktree, "site/dynamic/bad.toml", "[http\n")
    assert "dynamic/bad.toml" in refusal(check_snapshot, worktree / "site")


def test_snapshot_needs_the_static_file(worktree):
    (worktree / "site/static/traefik.yaml").unlink()
    assert "static/traefik.yaml" in refusal(check_snapshot, worktree / "site")


def test_snapshot_refuses_bad_static_file(worktree):
    write(worktree, "site/static/traefik.yaml", "entryPoints: [\n")
    assert "static/traefik.yaml" in refusal(check_snapshot, worktree / "site")


@pytest.mark.parametrize(
    "rel,text",
    [
        ("dynamic/upper.YAML", "http:\n  routers:\n    appliance-revision:\n      service: x\n"),
        ("dynamic/upper.Yml", "http:\n  routers: [\n"),
        ("dynamic/upper.TOML", "[http.middlewares.appliance.headers]\n"),
        ("dynamic/case.yaml", "HTTP:\n  Routers:\n    appliance-revision:\n      service: x\n"),
        ("dynamic/case.toml", "[Http.Middlewares.appliance.headers]\n"),
        ("dynamic/name.yaml", "http:\n  routers:\n    Appliance-Revision:\n      service: x\n"),
    ],
)
def test_snapshot_checks_each_spelling(worktree, rel, text):
    write(worktree, "site/" + rel, text)
    refusal(check_snapshot, worktree / "site")


@pytest.mark.parametrize(
    "text",
    [
        "http:\n  routers:\n    appliance-revision:\n      rule: '{{ .x }}'\n",
        "http:\n  middlewares:\n    appliance:\n      headers: {{ .x }}\n",
        "http:\n  middlewares: {appliance: {headers: {{ .x }}}}\n",
        "[http.middlewares.appliance.headers]\n# {{ .x }}\n",
        '[http.middlewares]\n  appliance = {{ .x }}\n',
    ],
)
def test_snapshot_checks_reserved_names_in_templates(worktree, text):
    write(worktree, "site/dynamic/tpl.yaml", text)
    assert "reserved" in refusal(check_snapshot, worktree / "site")


def test_snapshot_accepts_a_template_that_uses_the_appliance_middleware(worktree):
    text = "http:\n  routers:\n    app:\n      rule: Host(`appliance.example.org`)\n      middlewares: [appliance@file]\n      service: '{{ .x }}'\n"
    write(worktree, "site/dynamic/tpl.yaml", text)
    check_snapshot(worktree / "site")


@pytest.mark.parametrize(
    "rel,text,where",
    [
        ("dynamic/a.yaml", "http:\n  middleware\u017f:\n    appliance:\n      headers: {}\n", "http.'middleware\\u017f'"),
        ("dynamic/a.yaml", "http:\n  router\u017f:\n    appliance-revision:\n      service: x\n", "http.'router\\u017f'"),
        (
            "dynamic/a.yaml",
            "http:\n  routers:\n    !!binary YXBwbGlhbmNlLXJldmlzaW9u:\n      service: x\n",
            "http.routers.b'appliance-revision'",
        ),
        ("dynamic/a.yaml", "!!binary aHR0cA==:\n  routers:\n    appliance-revision: {service: x}\n", "b'http'"),
        ("dynamic/a.toml", '[http."middleware\u017f".appliance.headers]\n', "http.'middleware\\u017f'"),
        (
            "dynamic/a.yaml",
            "http:\n  services:\n    s:\n      loadBalancer:\n        servers:\n          - !!binary dXJs: http://x\n",
            "http.services.s.loadBalancer.servers.0.b'url'",
        ),
    ],
)
def test_snapshot_refuses_keys_that_are_not_ascii_text(worktree, rel, text, where):
    write(worktree, "site/" + rel, text)
    assert refusal(check_snapshot, worktree / "site") == f"{rel}: the key {where} is not ASCII text"


@pytest.mark.parametrize(
    "rel,text",
    [
        ("dynamic/.yaml", "http:\n  middlewares:\n    appliance:\n      headers: {}\n"),
        ("dynamic/sub/.YML", "http:\n  routers:\n    appliance-revision:\n      service: x\n"),
        ("dynamic/.toml", "[http.middlewares.appliance.headers]\n"),
    ],
)
def test_snapshot_reads_a_file_that_has_only_an_extension(worktree, rel, text):
    # Traefik reads the text after the last dot as the extension.
    write(worktree, "site/" + rel, text)
    reason = refusal(check_snapshot, worktree / "site")
    assert reason.startswith(f"{rel}: ") and "reserved" in reason


@pytest.mark.parametrize("name", [" early.yaml", "\x01.yaml", "!a.yaml", "!Appliance.yaml", "!appliance"])
def test_snapshot_refuses_dynamic_names_that_sort_before_the_appliance_directory(worktree, name):
    # Traefik reads the files in byte order, and keeps the first definition of a name.
    write(worktree, f"site/dynamic/{name}" + ("/x.yaml" if name == "!appliance" else ""), "http: {}\n")
    reason = refusal(check_snapshot, worktree / "site")
    assert reason.startswith(f"dynamic/{name}") and "reserved" in reason


@pytest.mark.parametrize("name", ["!appliance.yaml", "!b.yaml", "#x.yaml", ".x.yaml", "00-first.yaml", "Z.yaml"])
def test_snapshot_accepts_dynamic_names_that_sort_after_the_appliance_directory(worktree, name):
    write(worktree, f"site/dynamic/{name}", "http: {}\n")
    check_snapshot(worktree / "site")


@pytest.mark.parametrize(
    "rel,target",
    [
        ("dynamic/leak.yaml", "../secrets/hub-token"),
        ("dynamic", "secrets/.."),
        ("dynamic", "secrets"),
        ("dynamic/m.yaml", "../traefik.yaml"),
        ("certs/b.pem", "missing.pem"),
        ("certs/loop.pem", "loop.pem"),
    ],
)
def test_snapshot_refuses_a_link_to_a_path_that_is_not_in_the_commit(worktree, paths, rel, target):
    # The appliance adds secrets and traefik.yaml to the snapshot after the check.
    paths.secrets.mkdir(parents=True)
    paths.hub_token.write_text("TOKEN\n")
    link = worktree / "site" / rel
    if link.is_dir():
        shutil.rmtree(link)
    os.symlink(target, link)
    reason = refusal(make_snapshot, worktree, "site", "rev1", paths)
    assert reason == f"{rel}: the symbolic link points to a path that does not exist"
    assert not any(paths.snapshots.iterdir())


@pytest.mark.parametrize(
    "rel,target,owned",
    [
        ("dynamic/leak.yaml", "../secrets/hub-token", "secrets/hub-token"),
        ("dynamic/m.yaml", "../traefik.yaml", "traefik.yaml"),
        ("conf", "dynamic/!appliance", "dynamic/!appliance/appliance.yaml"),
    ],
)
def test_snapshot_refuses_a_link_to_a_path_of_the_appliance(worktree, rel, target, owned):
    write(worktree, "site/" + owned, "x")
    os.symlink(target, worktree / "site" / rel)
    reason = refusal(check_snapshot, worktree / "site")
    assert reason == f"{rel}: the symbolic link points to a path that is reserved for the appliance"
