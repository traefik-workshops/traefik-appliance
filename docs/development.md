# Development

## Build

You need an x86_64 Linux host with Nix, flakes and KVM:

```sh
nix build .#qcow2         # the AHV image
nix flake check           # all checks, VM tests included
scripts/release.sh out/   # the image, SHA256SUMS and the release notes
```

`scripts/release.sh` scans the binaries only when `govulncheck` is on the
`PATH`. The workflows run it like this:

```sh
nix shell --inputs-from . nixpkgs#govulncheck --command scripts/release.sh out
```

## Pins

- `nix/images.nix` pins each container image by digest. No other file names
  an image. The build takes the binaries from these images and checks them
  against a fixed hash.
- `flake.lock` pins nixpkgs.
- Each OpenTofu module commits its `.terraform.lock.hcl`.

## Tests

[`ci.yml`](https://github.com/traefik-workshops/traefik-appliance/blob/main/.github/workflows/ci.yml)
runs two jobs on each push and pull request.

The job `check` runs `nix flake check`. The checks are:

- `binaries-version`: the binaries in the image report the pinned versions;
- `pytest` and `scripts`: the unit tests of the appliance and of the scripts;
- `terraform-scripts`: shellcheck on the scripts of the OpenTofu modules, and
  their shell tests, which run the scripts against a fake `curl`;
- `docs`: the documentation site builds, with no broken link or anchor;
- the VM tests, in QEMU:
  - `boot`: cloud-init, the users, the login messages, the closed gate, the
    identity and invalid parameters;
  - `config`: serving, a dynamic change under load, refused commits, the gate,
    a static change, a first boot with Git down, a reboot with Git down;
  - `shutdown`: open requests during a power off;
  - `sops`: SOPS files, another age key, a reboot;
  - `telemetry`: OTLP export to a collector.

The job `opentofu` runs `tofu init -lockfile=readonly` and `tofu test` in the
two modules and in `terraform/examples/nutanix`. `tofu test` plans with a mock
provider.

What the tests leave out:

- The VM tests build a test VM from the appliance modules, not the qcow2 image
  with its AHV settings. No test boots the release image.
- Nothing tests the OpenTofu modules against a real Prism Central: the
  module tests use a mock provider and a fake `curl`. See
  [`nutanix-appliance`](https://github.com/traefik-workshops/traefik-appliance/blob/main/terraform/modules/nutanix-appliance/README.md#tests)
  and
  [`nutanix-flow-lb`](https://github.com/traefik-workshops/traefik-appliance/blob/main/terraform/modules/nutanix-flow-lb/README.md#tests).
- No test runs Traefik Hub, or uses the NoCloud datasource.
- No test checks the files in [Examples](examples/README.md).

## Pre-commit hooks

[`.pre-commit-config.yaml`](https://github.com/traefik-workshops/traefik-appliance/blob/main/.pre-commit-config.yaml)
holds the [pre-commit](https://pre-commit.com/) hooks. Install them once in
each clone:

```sh
uv tool install pre-commit
pre-commit install
```

The hooks run on the files of each commit:

- the file checks: trailing whitespace, end of file, YAML, JSON, merge
  conflict markers, large files and private keys;
- gitleaks, on the staged changes;
- shellcheck and actionlint;
- `tofu fmt -check`;
- the Python unit tests, when a file in `src/` or `schema/`, or
  `pyproject.toml`, changes;
- the shell tests of the OpenTofu modules, when a file in `terraform/`
  changes.

The commit-msg hook refuses a commit message with a `Co-Authored-By` trailer
that names an AI, or with a `Generated with` line.

pre-commit installs gitleaks, shellcheck and actionlint itself. The other
hooks need `uv`, `tofu`, `jq` and `bash` on the `PATH`. Nix and KVM are not
necessary: CI runs the Nix checks and the VM tests.

To run all the hooks on all the files:

```sh
pre-commit run --all-files
```

[`pre-commit.yml`](https://github.com/traefik-workshops/traefik-appliance/blob/main/.github/workflows/pre-commit.yml)
runs the lint hooks on all the files for each push and pull request. It skips
the two test hooks, because the `ci` workflow runs these tests. It also checks
all the commit messages, and scans all the commits with gitleaks. A commit
made with `git commit --no-verify` does not skip these checks.

An example in the documentation can show a private key. Put a placeholder in
angle brackets, such as `<the private key>`, on the line after the `BEGIN`
line. Then write the `END` line.
[`.gitleaks.toml`](https://github.com/traefik-workshops/traefik-appliance/blob/main/.gitleaks.toml)
accepts only this form. gitleaks refuses a different placeholder, such as `...`.

## Repository rules

- `main` takes changes only through a pull request with green checks. Nobody
  can push to `main` directly, and a workflow cannot either.
- Only a repository admin can create, move or delete a `v*` tag.
- A published release is immutable: its assets and its tag cannot change.

## Releases

A maintainer with the admin role releases a version with the tag
`v<VERSION>`, where `<VERSION>` is the content of the file
[`VERSION`](https://github.com/traefik-workshops/traefik-appliance/blob/main/VERSION):

```sh
version=$(cat VERSION)
git tag --annotate "v$version" --message "Traefik appliance $version"
git push origin "v$version"
```

[`release.yml`](https://github.com/traefik-workshops/traefik-appliance/blob/main/.github/workflows/release.yml)
then checks that the tag matches `VERSION` and that the tagged commit is on
`main`. It checks the versions of the binaries, runs the unit tests of the
appliance and of the scripts, builds the image, `SHA256SUMS` and the release
notes with `scripts/release.sh`, and publishes the GitHub release with
`scripts/publish.sh`. A tag with a `-`, such as `v0.1.0-alpha.3`, gives a
pre-release.

The release workflow does not run the VM tests, and it does not check that CI
passed on the tagged commit. Tag a commit on which CI is green.

A published release and its assets cannot change, so a fix needs a new
version.

A maintainer can also start the release workflow by hand on the tag, for
example after a failed run. It refuses to run on a branch. `scripts/publish.sh`
fails when the tag already has a published release. When the upload fails,
`gh` deletes the draft release that it made. If a cancelled run left a draft
release of the tag, delete it, then start the workflow.

## Update workflow

[`update.yml`](https://github.com/traefik-workshops/traefik-appliance/blob/main/.github/workflows/update.yml)
looks for a newer release of Traefik Proxy, Traefik Hub and git-sync in the
same major version. If there is one, it:

1. pins the new images by digest in `nix/images.nix`;
2. increments the last number of `VERSION`: `0.1.0-alpha.3` becomes
    `0.1.0-alpha.4`, and `0.1.0` becomes `0.1.1`;
3. updates nixpkgs, and runs all checks, VM tests included;
4. commits the change to `main`, tags it, builds the image and the release
    notes, and publishes the release.

The workflow pushes the commit and the tag in one atomic push: either both
reach GitHub, or neither does. The rules of `main` refuse this push, so a run
with `dry_run` set to `false` fails at the push and publishes nothing. Use a
dry run until the workflow opens a pull request.

A maintainer starts the workflow by hand. It ran each day until 2026-12-11;
the schedule stays off until the workflow opens a pull request for a person to
merge, instead of publishing a release itself.

The workflow stops when no image has a new release, so nixpkgs moves only with
an image update or with a release that a maintainer makes. A new major
version of an image needs a maintainer, because it can need a change of the
configuration.

To try the workflow without a release, start it by hand. Its input `dry_run`
is `true` by default: the workflow finds, tests and builds the update, and
does not push or publish it. The workflow runs only from `main`. Started from
another branch, it skips its job, also for a dry run.

## Release notes

[`scripts/release_notes.py`](https://github.com/traefik-workshops/traefik-appliance/blob/main/scripts/release_notes.py)
writes the release notes:

- the image file name, its SHA-256 and the nixpkgs revision;
- the changes since the previous release tag: each component with a link to
  its release notes, the nixpkgs diff, and the commits. The first release says
  "First release." instead;
- the published Traefik Proxy advisories that the release fixes, and those
  that still affect it;
- what govulncheck finds in `traefik`, `traefik-hub` and `git-sync`;
- the source container images, with their digests.

A query that fails goes into the notes as text and does not stop the release.
Traefik Hub has no public advisory list; its own release notes name its
security fixes. Nothing scans the OS packages from nixpkgs.

## The documentation site

[`docs.yml`](https://github.com/traefik-workshops/traefik-appliance/blob/main/.github/workflows/docs.yml)
publishes this site on GitHub Pages after a push to `main` that changes
`docs/`, `zensical.toml`, `flake.nix` or `flake.lock`. [Zensical](https://zensical.org/) builds it from `docs/` and
`zensical.toml`. The `docs` check of CI fails on a broken link or anchor.
