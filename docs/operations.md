# Operations

This page tells you how a release occurs, how the image stays up to date, and
how to build and test the appliance. It also lists the limits of the appliance.

- [Releases](#releases)
- [Automatic updates](#automatic-updates)
- [What the release notes contain](#what-the-release-notes-contain)
- [Continuous integration](#continuous-integration)
- [Build and test](#build-and-test)
- [Pins](#pins)
- [Limits](#limits)

## Releases

A person releases a version with the tag `v<VERSION>`. `VERSION` is the
content of the file [`VERSION`](https://github.com/traefik-workshops/traefik-appliance/blob/main/VERSION):

```sh
version=$(cat VERSION)
git tag --annotate "v$version" --message "Traefik appliance $version"
git push origin "v$version"
```

Then [`release.yml`](https://github.com/traefik-workshops/traefik-appliance/blob/main/.github/workflows/release.yml) does these steps:

1. It checks that the tag is `v` and the content of `VERSION`.
2. It checks the versions of the binaries, and runs the unit tests of the
   appliance and of the scripts.
3. It builds the qcow2 image, the file `SHA256SUMS` and the release notes, with
   `scripts/release.sh`.
4. It publishes the GitHub release with `scripts/publish.sh`. The release has
   the image and `SHA256SUMS` as files, and the release notes as its text.

A tag with a `-`, such as `v0.1.0-alpha.3`, gives a pre-release.

The release workflow does not run the virtual machine (VM) tests. The
[continuous integration](#continuous-integration) runs them for each push to
a branch.

## Automatic updates

Each day at 05:23 UTC, [`update.yml`](https://github.com/traefik-workshops/traefik-appliance/blob/main/.github/workflows/update.yml) does
these steps:

1. It looks for a new release of Traefik Proxy, Traefik Hub and git-sync, in
   the same major version. It stops when no image has a new release.
2. It pins each new image by digest in `nix/images.nix`, and increments
   `VERSION`. For example, `0.1.0-alpha.3` becomes `0.1.0-alpha.4`, and
   `0.1.0` becomes `0.1.1`.
3. It updates nixpkgs.
4. It runs all checks, with the VM tests.
5. It commits the change and tags it `v<VERSION>`.
6. It builds the image and the release notes, and shows the release notes in
   the job log and in the job summary.
7. It pushes the commit to `main` with the tag, and publishes the release.

A push with the workflow token starts no other workflow. Thus `release.yml`
does not build the same tag a second time.

A new major version needs a person, because it can need a change of the
configuration.

To test the update without a release, start the workflow by hand. The input
`dry_run` is `true` by default: the workflow finds, tests and builds the
update, but it does not push or publish it.

## What the release notes contain

[`scripts/release_notes.py`](https://github.com/traefik-workshops/traefik-appliance/blob/main/scripts/release_notes.py) writes the release
notes. They contain:

- the name of the image file, its SHA-256 checksum and the nixpkgs revision;
- the changes since the previous release tag. The first release shows "First
  release." instead:
  - each component that changed, with a link to its release notes;
  - the nixpkgs change, with a link to the diff;
  - the commits;
- the published Traefik Proxy advisories that the release fixes, and the ones
  that still affect it;
- the known vulnerabilities that govulncheck finds in the three binaries:
  `traefik`, `traefik-hub` and `git-sync`;
- the container images that the binaries come from, with their digests.

A failed query goes into the release notes as text. It does not stop the
release.

Traefik Hub has no public advisory list: its release notes tell its security
fixes. Nothing scans the OS packages from nixpkgs.

## Continuous integration

[`ci.yml`](https://github.com/traefik-workshops/traefik-appliance/blob/main/.github/workflows/ci.yml) runs `nix flake check` for each push
to a branch and for each pull request. The checks also build the documentation
site, and a broken link or anchor in `docs/` makes them fail.

[`docs.yml`](https://github.com/traefik-workshops/traefik-appliance/blob/main/.github/workflows/docs.yml)
publishes the site on
[GitHub Pages](https://traefik-workshops.github.io/traefik-appliance/) when a
push to `main` changes `docs/`. [Zensical](https://zensical.org/) builds it from
the Markdown pages in `docs/` and the settings in `zensical.toml`.

## Build and test

Build on an x86_64 Linux host with Nix, flakes and KVM:

```sh
nix build .#qcow2         # the AHV image
nix flake check           # all checks, with the VM tests
scripts/release.sh out/   # the image, SHA256SUMS and the release notes
```

`nix flake check` checks the versions of the binaries. It also runs the unit
tests of the appliance and of the scripts, and the VM tests: `boot`, `config`,
`shutdown` and `telemetry`.

`scripts/release.sh` scans the binaries only when `govulncheck` is on the
`PATH`. The workflows run it in this way:

```sh
nix shell --inputs-from . nixpkgs#govulncheck --command scripts/release.sh out
```

The OpenTofu modules have their own tests. See
[`nutanix-appliance`](https://github.com/traefik-workshops/traefik-appliance/blob/main/terraform/modules/nutanix-appliance/README.md#tests) and
[`nutanix-flow-lb`](https://github.com/traefik-workshops/traefik-appliance/blob/main/terraform/modules/nutanix-flow-lb/README.md#tests).

## Pins

- `nix/images.nix` pins each container image by digest. It is the only place
  that names an image.
- `flake.lock` pins nixpkgs.
- Each OpenTofu module commits its `.terraform.lock.hcl`.

## Limits

- A static change needs a new VM.
- A change of parameters needs a new VM.
- ACME is not available. See [Certificates](certificates.md).
- The appliance checks that each file decodes. It does not check that each router
  refers to a service that exists.
- The base64 form of the user-data on AHV must be 32000 bytes or less. A large
  certificate chain can be too long.
- The secrets in the user-data have copies in the hypervisor and on the VM. Root
  on the VM and the users of the hypervisor with access to the VM can read them.
- Each VM does one Git fetch in each `period`.
- The appliance keeps the 5 newest snapshots and the last good one.
- Some behaviours of Flow are not measured yet. See
  [Open questions](nutanix.md#open-questions).
