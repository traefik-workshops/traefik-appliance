# Examples

Files to copy. Each one has placeholders: the `<...>` values, `AAAA...`,
`AGE-SECRET-KEY-PQ-1...` and `AGE-SECRET-KEY-1...`. Replace them all before
you use a file.

> A cloud-init document with real values holds secrets. Do not commit it.

## cloud-init documents

One document goes to each VM. [Parameters](../parameters.md) explains each
key.

| File | Shows |
| --- | --- |
| [proxy-minimal.yaml](cloud-config/proxy-minimal.yaml) | The smallest document: Traefik Proxy and a public Git repository. |
| [hub-token.yaml](cloud-config/hub-token.yaml) | Traefik Hub, which the token selects. |
| [static-network.yaml](cloud-config/static-network.yaml) | A static address, DNS servers, an extra route and NTP servers. |
| [git-ssh.yaml](cloud-config/git-ssh.yaml) | Git over SSH with a deploy key. |
| [http-proxy-ca-bundle.yaml](cloud-config/http-proxy-ca-bundle.yaml) | An HTTP proxy for Git, and a private certificate authority (CA). |
| [sops-age-key.yaml](cloud-config/sops-age-key.yaml) | The age key that decrypts the SOPS files in Git. Needs a release after `v0.1.0-alpha.3`. |
| [tls-files.yaml](cloud-config/tls-files.yaml) | A certificate and its private key in `write_files`. |
| [all-parameters.yaml](cloud-config/all-parameters.yaml) | Every parameter in one document. |

Each document passes the validator of the appliance once you replace its
placeholders. Until then, `sops-age-key.yaml` and `all-parameters.yaml` fail,
because `AGE-SECRET-KEY-1...` is not a key.
[Check your own document](../parameters.md#check-a-document-before-you-deploy-it)
the same way. For VMs that OpenTofu creates, leave out `hostname`.

## A configuration repository

`config-repo/` is a small configuration repository. Copy its content to the
root of a new Git repository.

| File | Content |
| --- | --- |
| [static/traefik.yaml](config-repo/static/traefik.yaml) | The entry point `websecure` on port 443 with TLS, the log and the access log. |
| [dynamic/app.yaml](config-repo/dynamic/app.yaml) | A router for `app.example.org` with the middleware `appliance@file`, and a service with two servers. |
| [dynamic/tls.sops.yaml](config-repo/dynamic/tls.sops.yaml) | The certificate of `app.example.org`, not encrypted yet. |
| [.sops.yaml](https://github.com/traefik-workshops/traefik-appliance/blob/main/docs/examples/config-repo/.sops.yaml) | The SOPS rule: encrypt only `certFile` and `keyFile`, for the age key of the VMs. |

To use it:

1. Put your host name and server addresses in `dynamic/app.yaml`.
2. Either put your certificate in `dynamic/tls.sops.yaml` and encrypt it, as
    [SOPS in Git](../certificates.md#sops-in-git) shows, or delete
    `dynamic/tls.sops.yaml` and `.sops.yaml`. Do one of the two before the
    first commit: the appliance refuses a commit with a SOPS file that does not
    decrypt.
3. Commit and push.

Without a certificate, Traefik serves its default one, which no client
trusts. [Certificates](../certificates.md) lists the other ways to add yours.
[The configuration repository](../configuration.md) has the rules that each
commit must follow.

## OpenTofu

Each directory is a small OpenTofu root module that uses the modules of the
release `v0.1.0-alpha.3` from GitHub:

```hcl
source = "github.com/traefik-workshops/traefik-appliance//terraform/modules/nutanix-appliance?ref=v0.1.0-alpha.3"
```

| Directory | Shows |
| --- | --- |
| [two-vms/](terraform/two-vms/main.tf) | A set of 2 VMs from the qcow2 file of the release, behind a Flow load balancer session. |
| [rollout/](terraform/rollout/main.tf) | The same set, with the version in `terraform.tfvars`. |
| [hub-token/](terraform/hub-token/main.tf) | A set that runs Traefik Hub. The token comes from `TF_VAR_hub_token`, and a [template](terraform/hub-token/cloud-config.yaml.tftpl) puts it in the cloud-init document. |

With `rollout/`, a new version is a change of two values in
`terraform.tfvars`, then `tofu apply`:

```hcl
appliance_version = "<the new version>"
image_sha256      = "<sha256 of its qcow2 file, from SHA256SUMS of the release>"
```

The apply creates the new VMs, waits until they are HEALTHY, drains the old
VMs, and deletes them: see [Rollout](../nutanix.md#rollout).

[`terraform/examples/nutanix`](https://github.com/traefik-workshops/traefik-appliance/tree/main/terraform/examples/nutanix)
is the full example, with variables, outputs and a plan test. It takes the
modules from its own checkout, and these snippets take them from a release
tag, so do not mix the two.
[Deploy on Nutanix AHV](../nutanix.md) explains how the modules work.
