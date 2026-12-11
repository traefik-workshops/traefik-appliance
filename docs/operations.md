# Operations

## On the VM

The appliance runs these systemd units:

| Unit | What it does |
| --- | --- |
| `appliance-params-stored`, `appliance-params` | Validate the parameters at first boot, store them, and write the network, NTP, Git and Traefik settings from them at each boot. |
| `appliance-identity` | Makes an ed25519 key pair for the VM and prints its public key on the console. |
| `git-sync` | Fetches the configuration repository, once per `config.git.period`. It runs as the user `appliance-git` and retries without a limit. |
| `appliance-apply.path`, `appliance-apply.timer`, `appliance-apply` | Check and apply the newest commit after each sync. The timer runs the step again 60 seconds after each run, which retries a failed run. |
| `appliance-apply-boot` | Starts Traefik from the live revision at boot. |
| `traefik` | Traefik Proxy, or Traefik Hub when `/var/lib/appliance/edition` says `hub`. |
| `appliance-gate` | Opens and closes the [readiness gate](configuration.md#the-readiness-gate). |
| `nftables` | The firewall, with the table `inet appliance`. |

Everything logs to the journal, which keeps at most 500 MB. The VM has `curl`
and `jq` for checks, and no package manager.

The state is in `/var/lib/appliance/`:

| Path | Content |
| --- | --- |
| `params.json` | The stored parameters. |
| `params.error` | The validation error, if the parameters are invalid. |
| `state.json` | The revisions: `applied`, `pending`, `refused_rev` with `refused_reason`, `last_good` and `processed`, the last commit that the apply step looked at. |
| `git/current` | The checkout that git-sync keeps up to date. |
| `snapshots/<commit>` | The checked copies of the commits. |
| `live` | A link to the snapshot that Traefik runs, which Traefik sees as `/etc/traefik/`. |
| `identity/` | The key pair of the VM. |

The identity key pair is new for each VM, and the appliance makes it again
only when the VM UUID changes. Nothing uses it yet: it is there for a later
enrollment of the VMs.

## Troubleshooting

Start with the serial console of the VM. At each boot, the appliance writes
its identity and the result of the parameter step there:

```text
appliance: identity ssh-ed25519 AAAA... appliance
appliance: parameters applied
```

With invalid parameters, the second line is
`appliance: invalid parameters: <key>: <rule>`. Fix the cloud-init document
and deploy a new VM: see [Validation](parameters.md#validation).
`parameters applied` can show twice, because the parameter step runs once
before the network starts and once after cloud-init.

With no error on the console, log in over SSH and look at the journal:

```sh
journalctl -b -u git-sync -u appliance-apply -u appliance-apply-boot -u traefik -u appliance-gate
```

The apply step writes one line per commit:

```text
appliance-apply: applied <commit>
appliance-apply: pending <commit>: the static file changed, so only a new VM applies it
appliance-apply: refused <commit>: <reason>
```

A refusal after a reload adds what Traefik runs now, for example
`; <commit> stays live`.

These commands show the state of the VM:

```sh
# What the VM serves, and what it holds back or refused
curl -si http://127.0.0.1:9180/appliance/revision | grep -i '^x-appliance'
sudo jq . /var/lib/appliance/state.json

# Is the gate open? An open gate shows "accept".
sudo nft list chain inet appliance gate

# The commit that git-sync has: the link ends in its hash
sudo readlink /var/lib/appliance/git/current
```

The gate logs `appliance-gate: open` and `appliance-gate: closed` at each
change.

### Common cases

| What you see | Cause | What to do |
| --- | --- | --- |
| The gate stays closed on a new VM, and `traefik` is not running. | No good revision yet: Git is unreachable, the credential is wrong, or the first commit was refused. | Read the `git-sync` and `appliance-apply` lines. The VM applies the first good commit as soon as git-sync gets it. |
| `git-sync` logs errors on a VM that serves. | Git is unreachable. | No action needed. The VM keeps its revision, also after a reboot, and catches up when Git is back. |
| A commit is in `X-Appliance-Config-Refused`. | The reason is in the journal and in `refused_reason`. | Fix the files and push a new commit. A VM that serves a revision does not retry the same commit. |
| A commit stays in `X-Appliance-Config-Pending`. | The static file changed. | Replace the VMs, or push a commit that restores the static file. |
| `could not process <commit>: ...; the next run tries again` | A local error, for example a full disk. | Free the disk. The timer retries the same commit. |
| The VM serves, but a router does not answer. | Traefik skipped the router, or the backend is down. | Read the `traefik` lines: Traefik logs the router errors there. |

## Roll back

For a configuration change, push a commit that reverts it: `git revert` and a
push. A VM handles the revert like any other commit. A pending static change
goes away when a later commit restores the static file that the VM runs.

For a new appliance version, run a rollout to the previous version:
[Roll back a version](nutanix.md#roll-back-a-version).

## Limits

Changes:

- A static change, a new parameter, a new secret in the cloud-init document or
  a new version needs new VMs.
- A VM that serves a revision never retries a refused commit, and each VM
  checks only the newest commit at each fetch: see
  [Retries, new VMs and timing](configuration.md#retries-new-vms-and-timing).

Configuration:

- There is no ACME: see [Certificates](certificates.md).
- Traefik uses the file provider only, with no plugins.
- Some errors go live, such as a router that points to a missing service: see
  [What the checks catch](configuration.md#what-the-checks-catch).
- A dynamic router can take over the probe on the entry point `appliance`:
  see [The readiness gate](configuration.md#the-readiness-gate).

The VM:

- The image is x86_64 only, and boots with legacy BIOS. UEFI does not boot it.
- Nutanix AHV is the only tested platform. Another hypervisor with a config
  drive and a serial console can work, but nobody has tried one.
- The root file system is writable, and a change that someone makes by hand on
  a VM stays until the VM is replaced.
- The cloud-init document has a [size limit on AHV](parameters.md#the-document).
- The secrets have copies in the hypervisor and on the VM, decrypted SOPS
  files included: see [Where the secrets are](parameters.md#where-the-secrets-are).

Nutanix:

- Some behaviours of Flow are not measured yet: see
  [Open questions](nutanix.md#open-questions).

## Releases

A maintainer releases a version with the tag `v<VERSION>`, where `<VERSION>`
is the content of the file
[`VERSION`](https://github.com/traefik-workshops/traefik-appliance/blob/main/VERSION):

```sh
version=$(cat VERSION)
git tag --annotate "v$version" --message "Traefik appliance $version"
git push origin "v$version"
```

[`release.yml`](https://github.com/traefik-workshops/traefik-appliance/blob/main/.github/workflows/release.yml)
then checks that the tag matches `VERSION`, checks the versions of the
binaries, runs the unit tests of the appliance and of the scripts, builds the
image, `SHA256SUMS` and the release notes with `scripts/release.sh`, and
publishes the GitHub release with `scripts/publish.sh`. A tag with a `-`, such
as `v0.1.0-alpha.3`, gives a pre-release.

The release workflow does not run the VM tests, and it does not check that CI
passed on the tagged commit. Tag a commit on which CI is green.

Each release has two files: the qcow2 image and `SHA256SUMS`. Neither has a
signature. The checksum detects a damaged download, but anyone who can change
the release can change both files. The binaries in the image come from the
upstream container images of Traefik Proxy, Traefik Hub and git-sync, pinned
by digest in `nix/images.nix` and checked against a fixed hash at build time.

## Automatic updates

Each day at 05:23 UTC,
[`update.yml`](https://github.com/traefik-workshops/traefik-appliance/blob/main/.github/workflows/update.yml)
looks for a newer release of Traefik Proxy, Traefik Hub and git-sync in the
same major version. If there is one, it:

1. pins the new images by digest in `nix/images.nix`;
2. increments the last number of `VERSION`: `0.1.0-alpha.3` becomes
   `0.1.0-alpha.4`, and `0.1.0` becomes `0.1.1`;
3. updates nixpkgs, and runs all checks, VM tests included;
4. commits the change to `main`, tags it, builds the image and the release
   notes, and publishes the release.

GitHub starts no workflow for a push made with the workflow token, so
`release.yml` does not build the same tag again.

The version number does not say what changed inside: a patch release of the
appliance can carry a new minor version of Traefik. Read the release notes
before a rollout.

OS fixes from nixpkgs come only with such an update, or with a release that a
maintainer makes. A day without a new Traefik, Traefik Hub or git-sync release
brings no new nixpkgs. A new major version of an image needs a maintainer,
because it can need a change of the configuration.

To try the workflow without a release, start it by hand. Its input `dry_run`
is `true` by default: the workflow finds, tests and builds the update, and
does not push or publish it.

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

## Tests

[`ci.yml`](https://github.com/traefik-workshops/traefik-appliance/blob/main/.github/workflows/ci.yml)
runs `nix flake check` on each push and pull request. The checks are:

- `binaries-version`: the binaries in the image report the pinned versions;
- `pytest` and `scripts`: the unit tests of the appliance and of the scripts;
- `docs`: the documentation site builds, with no broken link or anchor;
- the VM tests, in QEMU:
  - `boot`: cloud-init, the users, the login messages, the closed gate, the
    identity and invalid parameters;
  - `config`: serving, a dynamic change under load, refused commits, the gate,
    a static change, a first boot with Git down, a reboot with Git down;
  - `shutdown`: open requests during a power off;
  - `sops`: SOPS files, another age key, a reboot;
  - `telemetry`: OTLP export to a collector.

What the tests leave out:

- The VM tests build a test VM from the appliance modules, not the qcow2 image
  with its AHV settings. No test boots the release image.
- Nothing tests the OpenTofu modules against a real Prism Central. The
  modules have their own tests, which CI does not run: `tofu test` plans with
  a mock provider, and the scripts run against a fake `curl`. See
  [`nutanix-appliance`](https://github.com/traefik-workshops/traefik-appliance/blob/main/terraform/modules/nutanix-appliance/README.md#tests)
  and
  [`nutanix-flow-lb`](https://github.com/traefik-workshops/traefik-appliance/blob/main/terraform/modules/nutanix-flow-lb/README.md#tests).
- No test runs Traefik Hub, or uses the NoCloud datasource.
- No test checks the files in [Examples](examples/README.md).

## Build and test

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

The pins:

- `nix/images.nix` pins each container image by digest. No other file names
  an image.
- `flake.lock` pins nixpkgs.
- Each OpenTofu module commits its `.terraform.lock.hcl`.

[`docs.yml`](https://github.com/traefik-workshops/traefik-appliance/blob/main/.github/workflows/docs.yml)
publishes this site on GitHub Pages after a push to `main` that changes
`docs/`. [Zensical](https://zensical.org/) builds it from `docs/` and
`zensical.toml`.
