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
| `traefik` | Traefik Proxy, or Traefik Hub when the parameters have a Hub token. `appliance-params` selects the binary in the drop-in `/run/systemd/system/traefik.service.d/50-appliance.conf`. |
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
its identity and the result of the parameter step there. The apply step and
the gate write their lines there too, so the order of the lines can change:

```text
appliance: identity ssh-ed25519 AAAA... appliance
appliance: parameters applied
appliance-gate: closed
appliance-apply: applied <commit>
appliance-gate: open
```

With invalid parameters, the parameter line is
`appliance: invalid parameters: <key>: <rule>`. Fix the cloud-init document
and deploy a new VM: see [Validation](parameters.md#validation).
`parameters applied` can show twice, because the parameter step runs once
before the network starts and once after cloud-init.

The console does not show the lines of `git-sync` and `traefik`. To read
them, log in over SSH and look at the journal:

```sh
journalctl -b -u git-sync -u appliance-apply -u appliance-apply-boot -u traefik -u appliance-gate
```

The apply step writes one line per commit, in the journal and on the console:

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
| The gate stays closed on a new VM, and `traefik` is not running. | No good revision yet: Git is unreachable, the credential is wrong, or the first commit was refused. | Read the `git-sync` and `appliance-apply` lines. The VM applies the first good commit as soon as git-sync gets it, and it tries a refused commit again about once a minute. |
| `git-sync` logs errors on a VM that serves. | Git is unreachable. | No action needed. The VM keeps its revision, also after a reboot, and catches up when Git is back. |
| A commit is in `X-Appliance-Config-Refused`. | The reason is in the journal and in `refused_reason`. | Fix the files and push a new commit. A VM that serves a revision does not try the same commit again. |
| A commit stays in `X-Appliance-Config-Pending`. | The static file changed. | Replace the VMs, or push a commit that restores the static file. |
| `could not process <commit>: ...; the next run tries again` | A local error, for example a full disk. | Free the disk. The timer retries the same commit. |
| `git/current is not a worktree of git-sync, so it is not read` | Something other than git-sync changed the link `/var/lib/appliance/git/current`. | Replace the VM. The apply step does not read the link until then. |
| `state.json does not decode, so the state starts from the live revision` | A power loss cut `state.json`. | No action needed. The VM keeps the live revision and checks the newest commit again. The old pending and refused commits are not in the state any more. |
| `refused <commit>: static/traefik.yaml: the file is nested too deeply` | The static file has too many nested levels. | Remove the deep nesting from the static file, then push a new commit. |
| The VM serves, but a router does not answer. | Traefik skipped the router, or the backend is down. | Read the `traefik` lines: Traefik logs the router errors there. |

## Roll back

For a configuration change, push a commit that reverts it: `git revert` and a
push. A VM handles the revert like any other commit. A pending static change
goes away when a later commit restores the static file that the VM runs.

For a new appliance version, run a rollout to the previous version:
[Roll back a version](nutanix.md#roll-back-a-version).

## Updates

A VM never updates itself. To run a new version, replace the VMs with a
[rollout](nutanix.md#rollout).

New versions appear on the
[releases page](https://github.com/traefik-workshops/traefik-appliance/releases).
Many come from an update workflow that a maintainer starts: when Traefik
Proxy, Traefik Hub or git-sync has a new release in the same major version,
the workflow tests it, increments the last number of the appliance version,
and publishes a release. [Update workflow](development.md#update-workflow)
has the details.

Before a rollout:

- Read the release notes. The version number does not say what changed: a
  patch release of the appliance can carry a new minor version of Traefik.
  The notes list the changed components, the nixpkgs diff, the Traefik Proxy
  advisories, and what govulncheck finds in the binaries.
- Record the SHA-256 from `SHA256SUMS`, and reuse that value in the rollout.
  Neither file of a release has a signature. The checksum detects a damaged
  download, but anyone who can change the release can change both files.

OS fixes from nixpkgs arrive only with such a release, or with one that a
maintainer makes. A day without a new release of Traefik Proxy, Traefik Hub
or git-sync brings no new nixpkgs, and nothing scans the OS packages.

Only the latest release gets security fixes. To report a vulnerability, see
[`SECURITY.md`](https://github.com/traefik-workshops/traefik-appliance/blob/main/SECURITY.md).

### Upgrade to 0.1.0-alpha.4

- The generation of a set now includes `vm_count`. The first `tofu apply`
  after you upgrade the modules to `v0.1.0-alpha.4` therefore replaces all VMs
  of each set once. It is an ordinary rollout and needs 2 × `vm_count` free
  addresses.
- Under `hub`, the static file accepts only `token` and `tokenFilePath`.
  Remove the other `hub` keys before the rollout: a new VM refuses a commit
  that has one, and it then has no revision to serve.
- The appliance refuses a commit with a `.sops.yaml` file in `dynamic/`. Move
  that file to the root of the repository before the rollout.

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
