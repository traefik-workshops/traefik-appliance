![Traefik appliance logo: a gopher chef holds a freshly baked Traefik appliance](assets/images/logo.png)

# Traefik appliance

The Traefik appliance is a NixOS virtual machine (VM) image that runs Traefik
Proxy, or Traefik Hub when you give it a Hub token. It takes its parameters
from a cloud-init document at first boot, and its Traefik configuration from a
Git repository. OpenTofu modules deploy a set of these VMs on Nutanix AHV
behind a Flow load balancer.

The project is an alpha, and Nutanix AHV is the only tested platform. These
pages follow the `main` branch, which can be ahead of the last release: SOPS
support, for example, is not in `v0.1.0-alpha.3`. The
[release notes](https://github.com/traefik-workshops/traefik-appliance/releases)
list the commits of each version.

To try it, follow the
[quick start](https://github.com/traefik-workshops/traefik-appliance#quick-start)
in the README. It creates one VM by hand in Prism Central.

## Pages

- [Parameters](parameters.md): the cloud-init document, its validation, and
  where the secrets end up.
- [The configuration repository](configuration.md): the Git layout, what
  happens to each commit, the response headers and the readiness gate.
- [Certificates](certificates.md): the ways to give Traefik your TLS
  certificates.
- [Deploy on Nutanix AHV](nutanix.md): the OpenTofu modules, rollouts and
  recovery.
- [Examples](examples/README.md): files to copy.
- [Operations](operations.md): what runs on the VM, troubleshooting, rollback,
  updates and limits.
- [Development](development.md): build, tests, and the release and update
  workflows.

## Terms

| Term | Meaning |
| --- | --- |
| Parameters | The `traefik_appliance` key of the cloud-init document (the user-data). The VM reads them once, at first boot. |
| Static configuration | `static/traefik.yaml` in the repository. Traefik reads it only when it starts. |
| Dynamic configuration | The files under `dynamic/`. Traefik reloads them without a restart. |
| Revision | A commit of the configuration repository, as a VM sees it. |
| Snapshot | The checked copy of one revision on the VM disk, in `/var/lib/appliance/snapshots/<commit>`. |
| Live revision | The revision that Traefik runs now, from its snapshot. |
| Pending | A commit that the VM holds back, because the static file differs from the live one. A new VM applies it. |
| Refused | A commit that failed a check, or that Traefik did not load in time. |
| Gate | The firewall rule that resets new TCP connections, and drops other new packets, until Traefik answers its local probe. |
| Set | The VMs of one `nutanix-appliance` module call. They share one cloud-init document and one Nutanix category, which the load balancer session selects. |
| Generation | An 8-character hash of the inputs of a set. A new generation replaces all VMs of the set. |
| Drain | The rollout step that takes the old VMs out of the load balancer session before their shutdown. |
