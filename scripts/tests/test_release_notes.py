import json

from release_notes import (
    fixed_advisories,
    in_range,
    open_advisories,
    parse_govulncheck,
    render_notes,
)


def advisory(ghsa, *ranges, state="published"):
    return {
        "ghsa_id": ghsa,
        "cve_id": None,
        "state": state,
        "severity": "high",
        "summary": f"summary of {ghsa}",
        "html_url": f"https://github.com/traefik/traefik/security/advisories/{ghsa}",
        "vulnerabilities": [{"vulnerable_version_range": r} for r in ranges],
    }


ADVISORIES = [
    advisory("GHSA-a", ">= 3.7.0, <= 3.8.1"),
    advisory("GHSA-b", "<= 3.8.2"),
    advisory("GHSA-c", "<= 3.7.0"),
    advisory("GHSA-d", "<= 3.8.1", state="draft"),
    advisory("GHSA-e", "< 2.11.65", ">= 3.7.0, < 3.8.2"),
]


def test_in_range_reads_each_bound():
    assert in_range("3.8.1", ">= 3.7.0, <= 3.8.1")
    assert not in_range("3.8.2", ">= 3.7.0, <= 3.8.1")
    assert in_range("3.8.0", "< 3.8.1")
    assert in_range("v3.8.1", "= v3.8.1")
    assert not in_range("3.8.1", "")
    assert not in_range("3.8.1", None)


def test_in_range_puts_a_release_after_its_release_candidates():
    assert not in_range("3.8.0", ">= v3.8.0-rc.1, <= v3.8.0-rc.3")
    assert in_range("v3.8.0-rc.2", ">= v3.8.0-rc.1, <= v3.8.0-rc.3")
    assert in_range("3.8.0-rc.10", "> v3.8.0-rc.9")
    assert in_range("3.8.0-rc.1", "< v3.8.0")


def test_fixed_advisories_lists_the_published_ones_that_the_new_version_leaves():
    fixed = fixed_advisories(ADVISORIES, "v3.8.1", "v3.8.2")
    assert [a["ghsa_id"] for a in fixed] == ["GHSA-a", "GHSA-e"]


def test_open_advisories_lists_the_published_ones_that_affect_the_version():
    assert [a["ghsa_id"] for a in open_advisories(ADVISORIES, "v3.8.2")] == ["GHSA-b"]


def test_parse_govulncheck_groups_the_findings_of_each_vulnerability():
    stream = "\n".join(
        json.dumps(o, indent=2)
        for o in [
            {"config": {"scanner_name": "govulncheck"}},
            {"osv": {"id": "GO-2026-1", "aliases": ["CVE-2026-1"], "summary": "Bad thing"}},
            {"osv": {"id": "GO-2026-2", "aliases": [], "summary": "Other thing"}},
            {"finding": {"osv": "GO-2026-1", "fixed_version": "v1.2.3",
                         "trace": [{"module": "golang.org/x/net", "function": "Serve"}]}},
            {"finding": {"osv": "GO-2026-1", "fixed_version": "v1.2.3",
                         "trace": [{"module": "golang.org/x/net"}]}},
            {"finding": {"osv": "GO-2026-2", "trace": [{"module": "stdlib"}]}},
        ]
    )
    assert parse_govulncheck(stream) == [
        {"id": "GO-2026-1", "aliases": ["CVE-2026-1"], "summary": "Bad thing",
         "module": "golang.org/x/net", "fixed": "v1.2.3", "called": True},
        {"id": "GO-2026-2", "aliases": [], "summary": "Other thing",
         "module": "stdlib", "fixed": None, "called": False},
    ]


def notes(**overrides):
    args = {
        "version": "0.1.1",
        "image": "traefik-appliance-0.1.1-x86_64.qcow2",
        "sha256": "abc",
        "nixpkgs": "new0000000000",
        "images": {"traefik": {"imageName": "docker.io/library/traefik",
                               "finalImageTag": "v3.8.2", "imageDigest": "sha256:1"}},
        "previous": {"tag": "v0.1.0", "nixpkgs": "old0000000000",
                     "images": {"traefik": {"finalImageTag": "v3.8.1"}},
                     "commits": ["Update Traefik Proxy to v3.8.2"]},
        "advisories": {"fixed": [ADVISORIES[0]], "open": [], "error": None},
        "vulns": {"traefik": []},
    }
    return render_notes(**{**args, **overrides})


def test_render_notes_lists_the_changes_since_the_previous_release():
    text = notes()
    assert "## Changes since v0.1.0" in text
    assert ("- Traefik Proxy: v3.8.1 → v3.8.2 "
            "([release notes](https://github.com/traefik/traefik/releases/tag/v3.8.2))") in text
    assert "- nixpkgs: `old0000` → `new0000`" in text
    assert "- Update Traefik Proxy to v3.8.2" in text


def test_render_notes_lists_the_fixed_advisories():
    text = notes()
    assert "[GHSA-a](https://github.com/traefik/traefik/security/advisories/GHSA-a)" in text
    assert "govulncheck finds no known vulnerability in `traefik`." in text


def test_render_notes_says_when_there_is_no_previous_release():
    text = notes(previous=None, advisories={"fixed": [], "open": [], "error": None})
    assert "First release." in text
    assert "## Changes since" not in text


def test_render_notes_shows_a_query_error_instead_of_failing():
    text = notes(advisories={"fixed": [], "open": [], "error": "HTTP 503"})
    assert "Could not read the Traefik Proxy advisories: HTTP 503" in text
