#!/usr/bin/env python3
"""Pin the newest release of each container image in nix/images.nix.

The script keeps the major version of each image, because a new major version
can need a change of the configuration. A person makes that change. When an
image changes, the script also increments VERSION.

The script needs skopeo and nix-prefetch-docker.
"""

import argparse
import json
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
IMAGES = ROOT / "nix" / "images.nix"
VERSION = ROOT / "VERSION"
FIELDS = ("imageName", "finalImageTag", "imageDigest", "hash", "binary")
TITLES = {"traefik-hub": "Traefik Hub", "traefik": "Traefik Proxy", "git-sync": "git-sync"}
RELEASE_TAG = re.compile(r"^v(\d+)\.(\d+)\.(\d+)$")
BLOCK = re.compile(r"^  ([\w-]+) = \{\n(.*?)^  \};\n", re.M | re.S)
FIELD = re.compile(r'^    (\w+) = "([^"]*)";$', re.M)


def release(tag):
    match = RELEASE_TAG.match(tag)
    return tuple(int(n) for n in match.groups()) if match else None


def newest_tag(current, tags):
    """Return the newest release tag after current in the same major, or None."""
    now = release(current)
    if now is None:
        raise ValueError(f"not a release tag: {current}")
    newer = [t for t in tags if (v := release(t)) and v[0] == now[0] and v > now]
    return max(newer, key=release, default=None)


def bump_version(version):
    match = re.fullmatch(r"(\d+\.\d+\.\d+-[0-9A-Za-z-]+\.)(\d+)", version)
    if match:
        return f"{match[1]}{int(match[2]) + 1}"
    match = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", version)
    if match:
        return f"{match[1]}.{match[2]}.{int(match[3]) + 1}"
    raise ValueError(f"cannot increment the version {version!r}")


def notes_url(name, tag):
    if name == "traefik":
        return f"https://github.com/traefik/traefik/releases/tag/{tag}"
    if name == "git-sync":
        return f"https://github.com/kubernetes/git-sync/releases/tag/{tag}"
    if name == "traefik-hub":
        return "https://doc.traefik.io/traefik-hub/api-management/release-notes"
    return None


def parse_images(text):
    images = {name: dict(FIELD.findall(body)) for name, body in BLOCK.findall(text)}
    for name, image in images.items():
        if tuple(image) != FIELDS:
            raise ValueError(f"{name}: the fields are {list(image)}, not {list(FIELDS)}")
    if not images:
        raise ValueError("no image found")
    return images


def render_images(images):
    lines = ["{"]
    for name, image in images.items():
        lines.append(f"  {name} = {{")
        lines += [f'    {key} = "{image[key]}";' for key in FIELDS]
        lines.append("  };")
    lines.append("}")
    return "\n".join(lines) + "\n"


def commit_message(changes):
    parts = [f"{TITLES.get(c['name'], c['name'])} to {c['new']}" for c in changes]
    if len(parts) == 1:
        return f"Update {parts[0]}"
    return "Update " + ", ".join(parts[:-1]) + " and " + parts[-1]


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def list_tags(image_name):
    return json.loads(run("skopeo", "list-tags", f"docker://{image_name}"))["Tags"]


def prefetch(image_name, tag):
    return json.loads(
        run(
            "nix-prefetch-docker", "--json", "--quiet", "--os", "linux", "--arch", "amd64",
            "--image-name", image_name, "--image-tag", tag,
        )
    )


def updated(name, image):
    tag = newest_tag(image["finalImageTag"], list_tags(image["imageName"]))
    if tag is None:
        print(f"{name}: {image['finalImageTag']} is the newest release")
        return image
    found = prefetch(image["imageName"], tag)
    print(f"{name}: {image['finalImageTag']} -> {tag}")
    return {**image, "finalImageTag": tag, "imageDigest": found["imageDigest"], "hash": found["hash"]}


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--message", type=Path, help="write the commit message to this file")
    args = parser.parse_args()

    old = parse_images(IMAGES.read_text())
    new = {name: updated(name, image) for name, image in old.items()}
    changes = [
        {"name": name, "old": old[name]["finalImageTag"], "new": new[name]["finalImageTag"]}
        for name in old
        if new[name] != old[name]
    ]
    if not changes:
        return
    IMAGES.write_text(render_images(new))
    VERSION.write_text(bump_version(VERSION.read_text().strip()) + "\n")
    if args.message:
        body = "A new upstream release is out. The update workflow made this change."
        args.message.write_text(f"{commit_message(changes)}\n\n{body}\n")


if __name__ == "__main__":
    main()
