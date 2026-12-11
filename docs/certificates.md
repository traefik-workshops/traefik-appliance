# Certificates

Traefik on the appliance takes its certificates from the dynamic configuration
only: a file path or inline PEM in `tls.certificates`. The appliance refuses
`certificatesResolvers`, so there is no ACME today. You bring the
certificates, in one of these ways:

| Method | Where the private key lives | How you rotate it | What it needs | Status |
| --- | --- | --- | --- | --- |
| [SOPS in Git](#sops-in-git) | Encrypted in Git. Decrypted on the VM disk. The age key is in the cloud-init document. | A commit. No new VM. | An age key pair and the `sops` command. A release after `v0.1.0-alpha.3`. | Available on `main` |
| [cloud-init `write_files`](#cloud-init-write_files) | In the cloud-init document, and on the VM disk. | New VMs. | No extra tool. | Available |
| [Plain PEM in Git](#plain-pem-in-git) | In clear text in Git, and on the VM disk. | A commit. | No extra tool. | Not recommended |
| [Traefik Hub `distributedAcme` with Vault](#traefik-hub-distributedacme-with-vault) | In HashiCorp Vault. | Automatic renewal. | A Hub token, Vault, and an ACME certificate authority (CA). | Planned |

Use SOPS when you can. Use `write_files` for a long-lived certificate, such as
one from a private CA, or on `v0.1.0-alpha.3`, which has no SOPS support.

## SOPS in Git

SOPS encrypts the certificate files of the configuration repository with age.
The VMs get the age secret key once, from cloud-init, and after that a
certificate rotation is an ordinary commit.

The appliance handles SOPS files like this:

- A file under `dynamic/` whose name ends in `.sops.yaml` or `.sops.yml`, in
  any letter case, is a SOPS file. A file named `.sops.yaml` and nothing else
  is the configuration of sops, and the appliance does not decrypt it. Keep
  it at the root of the repository. The appliance refuses a commit with this
  file in `dynamic/`, because Traefik would load it as a dynamic file.
- For each new commit, the appliance decrypts each SOPS file into the same
  name without `.sops`: `dynamic/tls.sops.yaml` becomes `dynamic/tls.yaml`.
  The usual checks and the reload follow.
- The decrypted files stay on the VM disk, in each kept snapshot, with mode
  0640 and group `traefik`. They survive a reboot.
- A file under `static/` cannot be a SOPS file.

The appliance refuses the commit, and the last good revision keeps serving,
when:

- a file does not decrypt;
- the VM has no age key;
- a SOPS file is a symbolic link;
- the decrypted name already exists, for example `tls.sops.yaml` and
  `tls.yaml` in the same directory;
- a file holds SOPS metadata but its name does not end in `.sops.yaml` or
  `.sops.yml`;
- a file named `.sops.yaml` or `.sops.yml`, in any letter case, is in
  `dynamic/` or in one of its subdirectories;
- sops does not finish within 30 seconds.

Traefik accepts inline PEM in `certFile` and `keyFile`, so one SOPS file can
hold a certificate and its private key.

### Set up SOPS

Run these steps in the root of the configuration repository.
[The example repository](examples/README.md#a-configuration-repository) has
each file.

1. Make an age key pair for the VMs:

    ```sh
    age-keygen -o appliance.agekey
    ```

    The command writes the secret key to the file and prints the public key.
    Do not commit the file. age 1.4 makes a post-quantum key by default, with a
    long public key that starts with `age1pq1`. The appliance accepts
    post-quantum and X25519 keys.

2. Put the public key in `.sops.yaml`:

    ```yaml
    creation_rules:
      - path_regex: 'dynamic/.*\.sops\.ya?ml$'
        encrypted_regex: '^(certFile|keyFile)$'
        age: age1...
    ```

    `encrypted_regex` encrypts only the values of `certFile` and `keyFile`, so
    the rest of the file stays readable in a review. Add your own age public
    key as a second recipient if you want to edit the file without the key
    that the VMs use.

3. Write the certificate chain and the private key in
    `dynamic/tls.sops.yaml`:

    ```yaml
    tls:
      certificates:
        - certFile: |
            -----BEGIN CERTIFICATE-----
            ...
          keyFile: |
            -----BEGIN PRIVATE KEY-----
            <the private key of app.example.org>
            -----END PRIVATE KEY-----
    ```

4. Encrypt the file, then commit it:

    ```sh
    sops --encrypt --in-place dynamic/tls.sops.yaml
    git add .sops.yaml dynamic/tls.sops.yaml
    git commit -m "Add the certificate of app.example.org"
    ```

    sops looks for `.sops.yaml` in the current directory and its parents.

5. Give the secret key to the VMs in `config.git.sops.age_key`. It is the line
    of `appliance.agekey` that starts with `AGE-SECRET-KEY-PQ-1` (post-quantum)
    or `AGE-SECRET-KEY-1` (X25519):

    ```yaml
    traefik_appliance:
      config:
        git:
          sops:
            age_key: AGE-SECRET-KEY-1...
    ```

    [sops-age-key.yaml](examples/cloud-config/sops-age-key.yaml) is a complete
    document.

### Rotate a certificate

Edit the file with sops, then commit and push it:

```sh
SOPS_AGE_KEY_FILE=appliance.agekey sops dynamic/tls.sops.yaml
```

The new certificate is live after the next sync, usually within one
`config.git.period`. A pending static change holds it back: see
[What happens to a commit](configuration.md#what-happens-to-a-commit).

### Change the age key

The age key is a parameter, so a new key means new VMs. This order avoids a
refused commit:

1. Add the new public key to `.sops.yaml`, next to the old one:

    ```yaml
    creation_rules:
      - path_regex: 'dynamic/.*\.sops\.ya?ml$'
        encrypted_regex: '^(certFile|keyFile)$'
        age:
          - age1...   # the old key
          - age1...   # the new key
    ```

2. Run `sops updatekeys dynamic/tls.sops.yaml` with a secret key that decrypts
    the file today, and commit. Both keys now decrypt it.
3. Deploy new VMs with the new secret key. With OpenTofu, that is a
    [rollout](nutanix.md#rollout).
4. Remove the old public key from `.sops.yaml`, run `sops updatekeys` again,
    and commit.

`sops updatekeys` keeps the data key of the file. That is enough for a planned
change, but not after a leak: whoever holds the old age key can decrypt an old
version of the file from the Git history, read the data key, and decrypt the
new versions too. If the old key leaked, also run this after step 4 for each
SOPS file, then commit:

```sh
SOPS_AGE_KEY_FILE=new.agekey sops rotate --in-place dynamic/tls.sops.yaml
```

Then replace the certificates themselves: the Git history still holds their
private keys under the old key.

## cloud-init `write_files`

Put the certificate and its private key in `write_files`, in the directory
`/var/lib/appliance/secrets/`:

```yaml
write_files:
  - path: /var/lib/appliance/secrets/app.crt
    permissions: "0640"
    content: |
      -----BEGIN CERTIFICATE-----
      ...
  - path: /var/lib/appliance/secrets/app.key
    permissions: "0640"
    content: |
      -----BEGIN PRIVATE KEY-----
      <the private key of app.example.org>
      -----END PRIVATE KEY-----
```

Traefik reads them as `/etc/traefik/secrets/<name>`. Refer to them in a
dynamic file in Git:

```yaml
# dynamic/tls.yaml
tls:
  certificates:
    - certFile: /etc/traefik/secrets/app.crt
      keyFile: /etc/traefik/secrets/app.key
```

[tls-files.yaml](examples/cloud-config/tls-files.yaml) is a complete document.

- Before it starts Traefik, the appliance sets each file to mode 0640 with the
  group `traefik`.
- Do not use the name `hub-token`: the appliance keeps the Hub token in that
  file.
- The VM reads the cloud-init document at first boot only, so a new
  certificate needs new VMs. With OpenTofu, a change of `cloud_config` is a
  [rollout](nutanix.md#rollout).
- A long chain can make the document exceed the
  [size limit of AHV](parameters.md#the-document).

## Plain PEM in Git

You can put the PEM inline in `certFile` and `keyFile`, or commit the files
and refer to them under `/etc/traefik/`. It works, but anyone who can read the
repository, or any clone, fork or backup of it, has the private key. On the
VM, the file lands in each snapshot with mode 0644, readable by every local
user. [SOPS](#sops-in-git) also rotates with a commit, and it keeps the key
encrypted in Git.

## Traefik Hub `distributedAcme` with Vault

> Planned. The appliance refuses `certificatesResolvers` today.

Traefik Hub gets the certificates from a CA with the ACME protocol (Automatic
Certificate Management Environment) and keeps them in HashiCorp Vault. All VMs
of a set use the same Vault storage, so they share the certificates, and Hub
renews them without a commit or a new VM.

It needs:

- a Traefik Hub token. Only Traefik Hub has `distributedAcme`;
- HashiCorp Vault as the storage. Traefik Hub logs in to Vault with a Vault
  token, with AppRole, or with a Kubernetes service account token;
- an ACME CA: the Vault PKI secrets engine as a private CA (see
  [Vault PKI](https://doc.traefik.io/traefik-hub/api-gateway/secure/tls/vault-pki)),
  or a public CA with the DNS-01 challenge.

The Traefik Hub documentation lists the options of
[the ACME resolvers](https://doc.traefik.io/traefik-hub/api-gateway/reference/install/tls/cert-resolvers/ref-certs-resolvers-acme).

## Why not local ACME

A local ACME resolver in each VM does not fit a set behind a load balancer.
With the HTTP-01 challenge, the CA sends the challenge to the load balancer,
which can pass it to a VM that did not ask for it. With any challenge, each VM
gets its own certificate and keeps it on its own disk.

Traefik has two more limits. Traefik Proxy has no secret manager integration:
it reads a certificate from the dynamic configuration only. And
Traefik Hub uses Vault only for ACME, as the storage of `distributedAcme` and
with Vault PKI as the CA; it does not read issued certificates from the Vault
KV secrets engine. For a certificate that you buy or that your team issues,
use SOPS or `write_files`.
