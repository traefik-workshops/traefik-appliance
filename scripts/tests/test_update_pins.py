from pathlib import Path

import pytest

from update_pins import (
    bump_version,
    commit_message,
    newest_tag,
    parse_images,
    render_images,
)

IMAGES_FILE = Path(__file__).resolve().parents[2] / "nix" / "images.nix"


def test_newest_tag_takes_the_highest_release_of_the_same_major():
    tags = ["v3.8.1", "v3.8.2", "v3.10.0", "v4.0.0", "v3.9.0-rc.1", "3.9.0", "latest", "v3.9"]
    assert newest_tag("v3.8.1", tags) == "v3.10.0"


def test_newest_tag_is_none_without_a_newer_release():
    assert newest_tag("v3.8.1", ["v3.8.0", "v3.8.1", "v4.0.0"]) is None


def test_newest_tag_never_goes_back():
    assert newest_tag("v3.8.1", ["v3.7.30"]) is None


def test_bump_version_increments_the_prerelease_number():
    assert bump_version("0.1.0-alpha.3") == "0.1.0-alpha.4"


def test_bump_version_increments_the_patch_of_a_release():
    assert bump_version("1.2.3") == "1.2.4"


def test_bump_version_refuses_an_unknown_form():
    with pytest.raises(ValueError):
        bump_version("1.2")


def test_render_images_gives_back_the_committed_file():
    text = IMAGES_FILE.read_text()
    assert render_images(parse_images(text)) == text


def test_parse_images_reads_each_field():
    images = parse_images(IMAGES_FILE.read_text())
    assert list(images) == ["traefik-hub", "traefik", "git-sync"]
    assert images["traefik"]["imageName"] == "docker.io/library/traefik"
    assert images["traefik"]["imageDigest"].startswith("sha256:")


def test_commit_message_names_one_update():
    changes = [{"name": "traefik", "old": "v3.8.1", "new": "v3.8.2"}]
    assert commit_message(changes) == "Update Traefik Proxy to v3.8.2"


def test_commit_message_names_all_updates():
    changes = [
        {"name": "traefik-hub", "old": "v3.21.14", "new": "v3.21.15"},
        {"name": "traefik", "old": "v3.8.1", "new": "v3.8.2"},
        {"name": "git-sync", "old": "v4.8.1", "new": "v4.8.2"},
    ]
    assert commit_message(changes) == (
        "Update Traefik Hub to v3.21.15, Traefik Proxy to v3.8.2 and git-sync to v4.8.2"
    )
