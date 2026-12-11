# Traefik appliance

A virtual machine (VM) image that runs Traefik. You import the image, you give
it a small cloud-init document, and it serves your sites with the Traefik
configuration from your Git repository.

> The appliance is an alpha. Nutanix AHV is the first platform.

## 🧭 What it is

The appliance is a box with Traefik inside.

- 📦 You get the box as a VM image. One version is one fixed set of software:
  NixOS, Traefik Proxy, Traefik Hub and git-sync.
- 🎛️ You give the box its parameters one time, at the first boot, with
  cloud-init.
- 🌿 The box reads the Traefik configuration from your Git repository, and
  follows each new commit.
- 🔑 With a Traefik Hub token, the box runs Traefik Hub. Without a token, it
  runs Traefik Proxy.
- ☁️ OpenTofu modules put a set of boxes on Nutanix AHV, behind a Flow load
  balancer.

## 💡 Why

- Nothing drifts. The build uses pinned inputs only, and the VM needs no
  container registry and no package repository. To change the version or a
  parameter, you replace the VM.
- A commit that changes only the dynamic configuration goes live with no failed
  requests and no restart.
- A broken commit does not go live. The VM refuses a commit that fails its
  checks or that Traefik does not load. The last good revision continues to
  serve.
- A firewall gate opens the entry points only while Traefik serves a complete
  configuration. Thus a load balancer sends traffic only to a ready VM.

## ⚡ Quick start

These steps create one VM by hand on Nutanix AHV. For a set of VMs behind a load
balancer, use OpenTofu: see [Deploy on Nutanix AHV](docs/nutanix.md).

1. Download the qcow2 file of a
   [release](https://github.com/traefik-workshops/traefik-appliance/releases).
   Compare its SHA-256 with the file `SHA256SUMS` of the release.
2. Make a Git repository. Copy `static/traefik.yaml` and `dynamic/app.yaml`
   from [the example repository](docs/examples/README.md#a-configuration-repository), and replace the
   server addresses. Add your certificates later: see
   [Certificates](docs/certificates.md).
3. Write the cloud-init document. This is the smallest document:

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

4. Upload the image to Prism Central, and create a VM from it. The VM needs
   2 vCPU, 2 GiB of memory, a disk of 20 GiB or more, and one network
   interface. Set legacy BIOS boot. Add a serial port to see the console
   messages.
5. Put the cloud-init document in the guest customization of the VM.
6. Start the VM. The appliance syncs the repository, starts Traefik, and opens
   the gate when Traefik answers.

The router of the example uses the middleware `appliance@file`. Thus each
response tells you which commit the VM serves. Until you add your certificate,
Traefik serves its default certificate, so this check uses `-k`:

```sh
curl -skI --resolve app.example.org:443:<VM address> https://app.example.org/ \
  | grep -i '^x-appliance-config-revision'
```

## 🔄 How it works

```text
cloud-init document ──(first boot)──┐
                                    ▼
Git repository ───(each period)───▶ appliance VM
                                    │ 1. checks the commit
                                    │ 2. makes it live
                                    │ 3. Traefik serves it
                                    │ 4. the gate opens
                                    ▼
                                    load balancer ──▶ users
```

- A commit that changes only `dynamic/` goes live with a hot reload.
- A commit that changes `static/` waits for a new VM.
- A commit that fails the checks never goes live. The last good revision
  continues to serve.

[The configuration repository](docs/configuration.md) tells you each rule.

## 📚 Documentation

Read it on the [documentation site](https://traefik-workshops.github.io/traefik-appliance/), or here in [`docs/`](docs/README.md).

| | Page | Read it to |
| --- | --- | --- |
| 🎛️ | [Parameters](docs/parameters.md) | write the cloud-init document of the VMs. |
| 🗂️ | [The configuration repository](docs/configuration.md) | write the Traefik configuration in Git, and know how a commit goes live. |
| 🔐 | [Certificates](docs/certificates.md) | choose how to give Traefik your TLS certificates. |
| 🚀 | [Deploy on Nutanix AHV](docs/nutanix.md) | deploy a set of VMs behind a Flow load balancer with OpenTofu. |
| 📋 | [Examples](docs/examples/README.md) | copy a cloud-init document, a configuration repository or an OpenTofu snippet. |
| 🛠️ | [Operations](docs/operations.md) | know how releases and updates occur, build and test the image, and know the limits. |

[`docs/README.md`](docs/README.md) is the index of the documentation.
