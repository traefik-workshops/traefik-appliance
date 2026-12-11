#!/usr/bin/env python3
"""Write the release notes of the appliance image in Markdown to stdout.

The notes list the changes since the previous release tag, the published
Traefik Proxy advisories that the release fixes or still has, and the known
vulnerabilities that govulncheck finds in the binaries. A failed query goes
into the notes as text. It does not stop the release.
"""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.request
from pathlib import Path

from update_pins import IMAGES, ROOT, TITLES, notes_url, parse_images

ADVISORIES_URL = (
    "https://api.github.com/repos/traefik/traefik/security-advisories"
    "?state=published&per_page=100"
)
BOUND = re.compile(r"^(<=|>=|<|>|=)\s*(v?\d+(?:\.\d+)*(?:-[0-9A-Za-z.-]+)?)$")
NEXT_LINK = re.compile(r'<([^>]+)>;\s*rel="next"')


def version_key(version):
    """Sort key of a SemVer version: a release comes after its pre-releases."""
    core, _, pre = version.lstrip("v").partition("-")
    numbers = tuple(int(n) for n in core.split("."))
    if not pre:
        return (numbers, 1, ())
    parts = tuple((0, int(p), "") if p.isdigit() else (1, 0, p) for p in pre.split("."))
    return (numbers, 0, parts)


def in_range(version, expression):
    """Tell if version satisfies a GitHub range, such as '>= 3.7.0, <= 3.8.1'."""
    if not expression or not expression.strip():
        return False
    value = version_key(version)
    checks = {
        "<": lambda b: value < b,
        "<=": lambda b: value <= b,
        ">": lambda b: value > b,
        ">=": lambda b: value >= b,
        "=": lambda b: value == b,
    }
    for part in expression.split(","):
        match = BOUND.match(part.strip())
        if not match or not checks[match[1]](version_key(match[2])):
            return False
    return True


def affects(advisory, version):
    if advisory.get("state") != "published":
        return False
    ranges = [v.get("vulnerable_version_range") for v in advisory.get("vulnerabilities") or []]
    return any(in_range(version, r) for r in ranges)


def fixed_advisories(advisories, old, new):
    return [a for a in advisories if affects(a, old) and not affects(a, new)]


def open_advisories(advisories, version):
    return [a for a in advisories if affects(a, version)]


def parse_govulncheck(text):
    """Return one entry for each vulnerability in a govulncheck JSON stream."""
    decoder = json.JSONDecoder()
    osv, found, pos = {}, {}, 0
    while True:
        while pos < len(text) and text[pos].isspace():
            pos += 1
        if pos >= len(text):
            break
        message, pos = decoder.raw_decode(text, pos)
        if isinstance(message.get("osv"), dict):
            osv[message["osv"]["id"]] = message["osv"]
        elif "finding" in message:
            finding = message["finding"]
            frame = (finding.get("trace") or [{}])[0]
            first = found.get(finding["osv"])
            found[finding["osv"]] = {
                "module": first["module"] if first else frame.get("module"),
                "fixed": first["fixed"] if first else finding.get("fixed_version"),
                "called": bool(first and first["called"]) or bool(frame.get("function")),
            }
    return [
        {
            "id": osv_id,
            "aliases": osv.get(osv_id, {}).get("aliases") or [],
            "summary": osv.get(osv_id, {}).get("summary", ""),
            **entry,
        }
        for osv_id, entry in found.items()
    ]


def advisory_line(advisory):
    cve = f" ({advisory['cve_id']})" if advisory.get("cve_id") else ""
    return (
        f"- [{advisory['ghsa_id']}]({advisory['html_url']}){cve}, "
        f"{advisory.get('severity', 'unknown')}: {advisory.get('summary', '')}"
    )


def vuln_line(vuln):
    aliases = f" ({', '.join(vuln['aliases'])})" if vuln["aliases"] else ""
    fixed = f" Fixed in {vuln['fixed']}." if vuln["fixed"] else " No fix yet."
    scope = "" if vuln["called"] else " The module is in the binary, but no vulnerable symbol."
    return (
        f"- [{vuln['id']}](https://pkg.go.dev/vuln/{vuln['id']}){aliases} "
        f"in {vuln['module']}: {vuln['summary']}.{fixed}{scope}"
    )


def changes_section(images, nixpkgs, previous):
    lines = []
    for name, image in images.items():
        old = previous["images"].get(name, {}).get("finalImageTag")
        new = image["finalImageTag"]
        if old != new:
            link = notes_url(name, new)
            notes = f" ([release notes]({link}))" if link else ""
            lines.append(f"- {TITLES.get(name, name)}: {old} → {new}{notes}")
    if previous["nixpkgs"] != nixpkgs:
        lines.append(
            f"- nixpkgs: `{previous['nixpkgs'][:7]}` → `{nixpkgs[:7]}` "
            f"([diff](https://github.com/NixOS/nixpkgs/compare/{previous['nixpkgs']}...{nixpkgs}))"
        )
    lines = lines or ["- No component changed."]
    if previous["commits"]:
        lines += ["", "Commits:", ""] + [f"- {c}" for c in previous["commits"]]
    return [f"## Changes since {previous['tag']}", "", *lines, ""]


def security_section(advisories, vulns):
    lines = ["## Security", ""]
    if advisories["error"]:
        lines += [f"Could not read the Traefik Proxy advisories: {advisories['error']}", ""]
    else:
        fixed = [advisory_line(a) for a in advisories["fixed"]] or ["- none"]
        still = [advisory_line(a) for a in advisories["open"]] or ["- none"]
        lines += ["Traefik Proxy advisories that this release fixes:", "", *fixed, ""]
        lines += ["Published Traefik Proxy advisories that still affect this release:", "", *still, ""]
    for name, found in vulns.items():
        if found is None:
            lines += [f"govulncheck did not scan `{name}`.", ""]
        elif not found:
            lines += [f"govulncheck finds no known vulnerability in `{name}`.", ""]
        else:
            lines += [f"govulncheck finds these known vulnerabilities in `{name}`:", ""]
            lines += [vuln_line(v) for v in found] + [""]
    lines += [
        "Traefik Hub has no public advisory list: its release notes tell its security fixes.",
        "Nothing scans the OS packages from nixpkgs.",
        "",
    ]
    return lines


def render_notes(version, image, sha256, nixpkgs, images, previous, advisories, vulns):
    lines = [
        f"# Traefik appliance {version}",
        "",
        f"- Image: `{image}`",
        f"- SHA-256: `{sha256}`",
        f"- nixpkgs: `{nixpkgs}`",
        "",
    ]
    lines += ["First release.", ""] if previous is None else changes_section(images, nixpkgs, previous)
    lines += security_section(advisories, vulns)
    lines += ["## Container images", "", "The binaries come from these container images:", ""]
    lines += [f"- `{i['imageName']}:{i['finalImageTag']}@{i['imageDigest']}`" for i in images.values()]
    return "\n".join(lines) + "\n"


def git(*args):
    return subprocess.run(
        ["git", "-C", str(ROOT), *args], check=True, capture_output=True, text=True
    ).stdout


def nixpkgs_rev(lock_text):
    return json.loads(lock_text)["nodes"]["nixpkgs"]["locked"]["rev"]


def previous_release(version):
    try:
        tag = git(
            "describe", "--tags", "--abbrev=0", "--match", "v*", "--exclude", f"v{version}", "HEAD"
        ).strip()
    except subprocess.CalledProcessError:
        return None
    return {
        "tag": tag,
        "images": parse_images(git("show", f"{tag}:nix/images.nix")),
        "nixpkgs": nixpkgs_rev(git("show", f"{tag}:flake.lock")),
        "commits": git("log", "--no-merges", "--format=%s", f"{tag}..HEAD").splitlines(),
    }


def fetch_advisories():
    headers = {"Accept": "application/vnd.github+json"}
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    items, url = [], ADVISORIES_URL
    while url:
        request = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(request, timeout=30) as response:
            items += json.load(response)
            match = NEXT_LINK.search(response.headers.get("Link") or "")
        url = match[1] if match else None
    return items


def scan(binaries):
    tool = shutil.which("govulncheck")
    found = {}
    for path in sorted(Path(binaries).iterdir()):
        if tool is None:
            found[path.name] = None
            continue
        result = subprocess.run(
            [tool, "-mode=binary", "-format=json", str(path)], capture_output=True, text=True
        )
        if result.returncode != 0:
            print(f"govulncheck {path.name}: {result.stderr.strip()}", file=sys.stderr)
        found[path.name] = parse_govulncheck(result.stdout) if result.returncode == 0 else None
    return found


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--version", required=True)
    parser.add_argument("--image", required=True, help="the file name of the qcow2 image")
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--binaries", type=Path, help="a directory with the binaries to scan")
    args = parser.parse_args()

    images = parse_images(IMAGES.read_text())
    previous = previous_release(args.version)
    try:
        advisories, error = fetch_advisories(), None
    except (OSError, ValueError) as exc:
        advisories, error = [], str(exc)
    proxy = images["traefik"]["finalImageTag"]
    old_proxy = previous["images"].get("traefik", {}).get("finalImageTag") if previous else None
    print(
        render_notes(
            version=args.version,
            image=args.image,
            sha256=args.sha256,
            nixpkgs=nixpkgs_rev((ROOT / "flake.lock").read_text()),
            images=images,
            previous=previous,
            advisories={
                "fixed": fixed_advisories(advisories, old_proxy, proxy) if old_proxy else [],
                "open": open_advisories(advisories, proxy),
                "error": error,
            },
            vulns=scan(args.binaries) if args.binaries else {},
        ),
        end="",
    )


if __name__ == "__main__":
    main()
