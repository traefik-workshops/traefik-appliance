# Examples

Each example is a real file. Copy it, and replace each `<...>` value. The
values `AAAA...`, `AGE-SECRET-KEY-PQ-1...` and `AGE-SECRET-KEY-1...` are also placeholders.

> Do not commit a cloud-init document with real values. It holds secrets.

- [cloud-init documents](#cloud-init-documents)
- [A configuration repository](#a-configuration-repository)
- [OpenTofu](#opentofu)

## cloud-init documents

Give one document to each virtual machine (VM).
[Parameters](../parameters.md) tells what each key does.

| File | What it shows |
| --- | --- |
| [proxy-minimal.yaml](cloud-config/proxy-minimal.yaml) | The smallest document: Traefik Proxy and a public Git repository. |
| [hub-token.yaml](cloud-config/hub-token.yaml) | Traefik Hub. The token selects it. |
| [static-network.yaml](cloud-config/static-network.yaml) | A static address, DNS servers, one more route and NTP servers. |
| [git-ssh.yaml](cloud-config/git-ssh.yaml) | Git over SSH with a deploy key. |
| [http-proxy-ca-bundle.yaml](cloud-config/http-proxy-ca-bundle.yaml) | An HTTP proxy for Git, and a private certificate authority (CA). |
| [sops-age-key.yaml](cloud-config/sops-age-key.yaml) | The age key that decrypts the SOPS files in Git. |
| [tls-files.yaml](cloud-config/tls-files.yaml) | A certificate and its private key in `write_files`. |
| [all-parameters.yaml](cloud-config/all-parameters.yaml) | Each parameter in one document. |

Each document passes the validator of the appliance. You can
[check your own document](../parameters.md#check-a-document-before-you-deploy-it)
in the same way.

When the OpenTofu module creates the VMs, remove the key `hostname`. The module
gives each VM its VM name as host name.

## A configuration repository

The directory `config-repo/` is a small configuration repository.
Copy its content to the root of a new Git repository.

| File | What it does |
| --- | --- |
| [static/traefik.yaml](config-repo/static/traefik.yaml) | The static file: the entry point `websecure` on port 443 with TLS, the log and the access log. |
| [dynamic/app.yaml](config-repo/dynamic/app.yaml) | A router for `app.example.org` with the middleware `appliance@file`, and a service with two servers. |
| [dynamic/tls.sops.yaml](config-repo/dynamic/tls.sops.yaml) | The certificate of `app.example.org` before the SOPS encryption. |
| [.sops.yaml](https://github.com/traefik-workshops/traefik-appliance/blob/main/docs/examples/config-repo/.sops.yaml) | The SOPS rule: encrypt only `certFile` and `keyFile`, for the age key of the appliances. |

To use it:

1. Replace the host name and the server addresses in `dynamic/app.yaml`.
2. Put your certificate in `dynamic/tls.sops.yaml`, and encrypt the file. Do
   the steps in [SOPS in Git](../certificates.md#2-sops-in-git).
3. Commit and push.

To use another method for the certificates, remove `dynamic/tls.sops.yaml` and
`.sops.yaml`. [Certificates](../certificates.md) tells you the other methods.

The example passes the checks of the appliance.
[The configuration repository](../configuration.md) tells you the rules.

## OpenTofu

Each directory is a small OpenTofu root module. It uses the modules of the
release `v0.1.0-alpha.3` from GitHub:

```hcl
source = "github.com/traefik-workshops/traefik-appliance//terraform/modules/nutanix-appliance?ref=v0.1.0-alpha.3"
```

| Directory | What it shows |
| --- | --- |
| [two-vms/](terraform/two-vms/main.tf) | A set of 2 VMs from the qcow2 file of the release, behind a Flow load balancer session. |
| [rollout/](terraform/rollout/main.tf) | The same set with the version in `terraform.tfvars`. Change it to roll out a new version. |
| [hub-token/](terraform/hub-token/main.tf) | A set that runs Traefik Hub. The token comes from `TF_VAR_hub_token`, and a [template](terraform/hub-token/cloud-config.yaml.tftpl) puts it in the cloud-init document. |

To roll out a new version with `rollout/`, change two values in
`terraform.tfvars`, then run `tofu apply`:

```hcl
appliance_version = "<the new version>"
image_sha256      = "<sha256 of its qcow2 file, from SHA256SUMS of the release>"
```

The apply creates the new VMs, waits until they are HEALTHY, drains the old VMs,
and then deletes them. [Rollout](../nutanix.md#rollout) tells each step.

[`terraform/examples/nutanix`](https://github.com/traefik-workshops/traefik-appliance/tree/main/terraform/examples/nutanix) is the full
example, with variables, outputs and a plan test. Do not copy these snippets
into it. [Deploy on Nutanix AHV](../nutanix.md) tells how the modules work.
