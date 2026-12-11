<p align="center"><img src="docs/assets/images/logo.png" alt="Traefik appliance logo: a gopher chef holds a freshly baked Traefik appliance" width="240"></p>

# Traefik appliance

A NixOS virtual machine image that runs Traefik Proxy, or Traefik Hub when you
give it a Hub token. You set its parameters once, at first boot, with a
cloud-init document. After that, the VM pulls its Traefik configuration from
your Git repository and applies each new commit.

> Status: alpha. Nutanix AHV is the only platform that the project tests. The
> image is an x86_64 qcow2 that boots with legacy BIOS.

## Why use it

- Each version is one build of NixOS, Traefik Proxy, Traefik Hub and git-sync
  from pinned inputs. The VM has no Nix, no container runtime and no package
  manager: to upgrade, you replace the VMs.
- The Traefik configuration lives in your Git repository. A commit that changes
  only dynamic configuration goes live with a reload: Traefik does not restart,
  and open requests finish.
- The appliance refuses a commit that does not parse, that breaks the
  appliance rules, or that Traefik does not load in time (15 seconds for a
  reload). The last good revision keeps serving.
- A firewall rule, the gate, resets new connections until Traefik answers a
  local probe. A load balancer with a TCP health check sees the VM as healthy
  only once Traefik serves a revision.
- With the `appliance@file` middleware, each response names the commit that
  the VM serves, the commit that waits for a new VM, and the last refused one.
- OpenTofu modules run a set of VMs behind a Nutanix Flow load balancer. A
  rollout creates the new VMs first, then drains and deletes the old ones.

## Quick start

This creates one VM by hand in Prism Central. For a set of VMs behind a load
balancer, use the OpenTofu modules: see
[Deploy on Nutanix AHV](docs/nutanix.md).

1. Download the qcow2 file and `SHA256SUMS` of a
   [release](https://github.com/traefik-workshops/traefik-appliance/releases).
2. Check the download:

   ```sh
   sha256sum -c SHA256SUMS
   ```

3. Create a Git repository from `static/traefik.yaml` and `dynamic/app.yaml`
   of the [example repository](docs/examples/README.md#a-configuration-repository),
   with your backend addresses in `dynamic/app.yaml`. The certificates can
   come later: see [Certificates](docs/certificates.md).
4. Write the cloud-init document. This one has no Git credential, so the VM
   must be able to clone the repository without one. For a token or an SSH
   key, see [Parameters](docs/parameters.md).

   ```yaml
   #cloud-config
   hostname: edge-1
   users:
     - name: ops
       sudo: ALL=(ALL) NOPASSWD:ALL
       ssh_authorized_keys: ["ssh-ed25519 AAAA... ops@example.org"]
   traefik_appliance:
     version: 1
     config:
       source: git
       git:
         url: https://git.example.org/edge/traefik-configs.git
   ```

5. Upload the image to Prism Central.
6. Create a VM from the image with 2 vCPUs, 2 GiB of memory, a 20 GiB disk,
   legacy BIOS boot, one NIC on a subnet with DHCP, and a serial port for the
   console messages.
7. Paste the cloud-init document into the guest customization of the VM.
8. Power on the VM.

The VM checks its parameters, clones the repository, starts Traefik, and opens
the gate when Traefik answers. The example router uses the `appliance@file`
middleware, so each response carries the commit that the VM serves. Traefik
uses its default certificate until you add yours, hence the `-k`:

```sh
curl -skI --resolve app.example.org:443:<VM address> https://app.example.org/ \
  | grep -i '^x-appliance-config-revision'
```

If the VM does not answer, read its serial console, then
[Troubleshooting](docs/operations.md#troubleshooting).

## How it works

```text
cloud-init document ── parameters, at first boot ──┐
                                                   ▼
Git repository ─────── each new commit ────▶ appliance VM ────▶ backends
                                                   ▲
clients ────▶ load balancer ───────────────────────┘
              (sends traffic once the gate is open)
```

Each VM fetches the repository every 60 seconds by default, and checks each
new commit. A dynamic change goes live with a reload. A change of
`static/traefik.yaml` waits for new VMs. A commit that fails a check is
refused. [The configuration repository](docs/configuration.md) has the
details, and [Operations](docs/operations.md#limits) lists the limits: no
ACME, the file provider only, new VMs for each static or parameter change.

## Documentation

Read it on the
[documentation site](https://traefik-workshops.github.io/traefik-appliance/),
or in [`docs/`](docs/README.md):

- 🎛️ [Parameters](docs/parameters.md): the cloud-init document.
- 🗂️ [Configuration repository](docs/configuration.md): the Git layout,
  and what happens to each commit.
- 🔐 [Certificates](docs/certificates.md): how to give Traefik your TLS
  certificates.
- 🚀 [Deploy on Nutanix AHV](docs/nutanix.md): a set of VMs behind a Flow load
  balancer, with OpenTofu.
- 📋 [Examples](docs/examples/README.md): cloud-init documents, a
  configuration repository and OpenTofu snippets to copy.
- 🛠️ [Operations](docs/operations.md): what runs on the VM, troubleshooting,
  updates and limits.
- 🧱 [Development](docs/development.md): build, tests, and the release and
  update workflows.

## Security

Report a vulnerability in private: see [`SECURITY.md`](SECURITY.md).
