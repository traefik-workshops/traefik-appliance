# Certificates

This page tells you how to give Traefik the TLS certificates of your sites on
each virtual machine (VM) of the appliance. Use the first method in the table
that you can use. Traefik Hub methods come first.

- With a Traefik Hub token: use method 1 when it is available. Until then, use
  method 2.
- Without a Traefik Hub token: use method 2.
- Use method 3 for a long-lived certificate when you cannot use SOPS.

## How to add certificates to the appliance

| Method | Where the private key lives | How a rotation works | What it needs | Status |
| --- | --- | --- | --- | --- |
| 1. [Traefik Hub `distributedAcme` with Vault](#1-traefik-hub-distributedacme-with-vault) | In HashiCorp Vault. | Automatic renewal. All VMs of a set share the certificates. | A Hub token, Vault, and an ACME certificate authority (CA). | 🕓 Planned |
| 2. [SOPS in Git](#2-sops-in-git) | In Git, encrypted with age. The age key is in the user-data. | A commit. It is live after the next sync, with no new VM. | An age key pair and the `sops` command. | ✅ Available |
| 3. [cloud-init `write_files`](#3-cloud-init-write_files) | In the user-data. | New VMs: a rollout. | Nothing more. | ✅ Available |
| 4. [Plain PEM in Git](#4-plain-pem-in-git) | In Git, in clear text. | A commit. | Nothing more. | ⚠️ Not recommended |

Do not use [local ACME with HTTP-01](#do-not-use-local-acme-with-http-01)
behind the load balancer.

## 1. Traefik Hub `distributedAcme` with Vault

> This method is planned. It is not available yet: the appliance refuses
> `certificatesResolvers` today.

Traefik Hub gets the certificates from a CA with the ACME protocol (Automatic
Certificate Management Environment), and keeps them in HashiCorp Vault. All VMs
of a set use the same Vault storage, so they share the certificates. Traefik
Hub renews them automatically. No person handles a private key, and a renewal
needs no commit and no new VM.

It needs:

- a Traefik Hub token. Only Traefik Hub has `distributedAcme`;
- HashiCorp Vault as the storage. Traefik Hub logs in to Vault with a Vault
  token, with AppRole, or with a Kubernetes service account token;
- an ACME CA. Use one of these:
  - the Vault PKI secrets engine as a private CA. See
    [Vault PKI](https://doc.traefik.io/traefik-hub/api-gateway/secure/tls/vault-pki);
  - a public CA with the DNS-01 challenge.

The Traefik Hub documentation tells the options of
[the ACME resolvers](https://doc.traefik.io/traefik-hub/api-gateway/reference/install/tls/cert-resolvers/ref-certs-resolvers-acme).

## 2. SOPS in Git

SOPS (Secrets OPerationS) encrypts the certificate files of the configuration
repository with age. The VMs get the age key one time, from cloud-init. After
that, a rotation is a commit.

How it works:

- A file under `dynamic/` with a name that ends in `.sops.yaml` or `.sops.yml`
  is a SOPS file. Upper case and lower case are the same, as for the file
  extensions in Traefik. A file with the name `.sops.yaml` only is the
  configuration of sops. The appliance does not decrypt it.
- At each sync, the appliance decrypts each SOPS file into the same name without
  `.sops`. For example, `dynamic/tls.sops.yaml` gives `dynamic/tls.yaml`.
- Then the normal checks and the hot reload run, as for each commit.
- If a file does not decrypt, the appliance refuses the revision. The last good
  revision continues to serve, and `X-Appliance-Config-Refused` shows the
  commit.
- A file under `static/` cannot be a SOPS file.
- The appliance also refuses the revision in these cases:
  - the VMs have no age key;
  - a SOPS file is a symbolic link;
  - the decrypted name already exists, for example `tls.sops.yaml` and
    `tls.yaml` in the same directory;
  - a file holds SOPS metadata, but its name does not end in `.sops.yaml` or
    `.sops.yml`;
  - sops does not finish within 30 s.

Traefik accepts the PEM content inline in `certFile` and `keyFile`. Thus one
SOPS file holds the certificate and its private key.

### Set up SOPS

Do these steps in the root of the configuration repository.
[The example repository](examples/README.md#a-configuration-repository) has each file.

1. Make an age key pair for the appliances:

   ```sh
   age-keygen -o appliance.agekey
   ```

   The command writes the secret key to the file, and shows the public key
   (`age1...`). Do not commit the file.

   age 1.4 makes a post-quantum key by default. Its public key starts with
   `age1pq1` and is long. The appliance accepts post-quantum keys and X25519
   keys.

2. Put the public key in `.sops.yaml`:

   ```yaml
   creation_rules:
     - path_regex: 'dynamic/.*\.sops\.ya?ml$'
       encrypted_regex: '^(certFile|keyFile)$'
       age: age1...
   ```

   `encrypted_regex` encrypts only the values of `certFile` and `keyFile`. The
   other keys stay readable in a review. You can add your own age public key as
   a second recipient. Then you can edit the file without the key of the
   appliances.

3. Write the certificate chain and the private key inline in
   `dynamic/tls.sops.yaml`:

   ```yaml
   tls:
     certificates:
       - certFile: |
           -----BEGIN CERTIFICATE-----
           ...
         keyFile: |
           -----BEGIN PRIVATE KEY-----
           ...
   ```

4. Encrypt the file, then commit it:

   ```sh
   sops --encrypt --in-place dynamic/tls.sops.yaml
   git add .sops.yaml dynamic/tls.sops.yaml
   git commit -m "Add the certificate of app.example.org"
   ```

   sops finds `.sops.yaml` in the current directory or in a parent directory.

5. Give the secret key to the VMs in `config.git.sops.age_key`. The secret key
   is the line of `appliance.agekey` that starts with `AGE-SECRET-KEY-PQ-1`
   (post-quantum key) or `AGE-SECRET-KEY-1` (X25519 key):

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

sops decrypts the file in your editor, and encrypts it again when you close
the editor. The new certificate is live after the next sync, within one
`config.git.period`. You do not need a new VM.

### Change the age key

A new age key is a new parameter, so it needs new VMs. To change the key with
no refused revision:

1. Add the new public key to `.sops.yaml`, next to the old key:

   ```yaml
   creation_rules:
     - path_regex: 'dynamic/.*\.sops\.ya?ml$'
       encrypted_regex: '^(certFile|keyFile)$'
       age:
         - age1...   # the old key
         - age1...   # the new key
   ```

2. Run `sops updatekeys dynamic/tls.sops.yaml` with a secret key that decrypts
   the file now. Commit the file. Now each key decrypts it.
3. Deploy new VMs with the new secret key. With OpenTofu, this is a
   [rollout](nutanix.md#rollout).
4. Remove the old public key from `.sops.yaml`. Run `sops updatekeys` again,
   and commit.

The age key is in the user-data, with the other secrets. See
[Where the secrets are](parameters.md#where-the-secrets-are).

## 3. cloud-init `write_files`

Give the certificate and its private key in `write_files`, in the directory
`/var/lib/appliance/secrets/`:

```yaml
write_files:
  - path: /var/lib/appliance/secrets/app.crt
    content: |
      -----BEGIN CERTIFICATE-----
      ...
  - path: /var/lib/appliance/secrets/app.key
    content: |
      -----BEGIN PRIVATE KEY-----
      ...
```

Traefik reads these files as `/etc/traefik/secrets/<name>`. Refer to them in a
dynamic file in Git:

```yaml
# dynamic/tls.yaml
tls:
  certificates:
    - certFile: /etc/traefik/secrets/app.crt
      keyFile: /etc/traefik/secrets/app.key
```

[tls-files.yaml](examples/cloud-config/tls-files.yaml) is a complete document.

- The appliance gives each file the mode 0640 and the group `traefik`.
- Do not use the name `hub-token`. The appliance keeps the Hub token in that
  file.
- The VM reads the user-data at the first boot only. Thus a rotation needs new
  VMs. With OpenTofu, a change of `cloud_config` is a
  [rollout](nutanix.md#rollout).
- On AHV, the base64 form of the user-data must be 32000 bytes or less. A long
  certificate chain can be too long.

Use this method for a long-lived certificate, for example from a private CA.

## 4. Plain PEM in Git

Put the PEM content inline in `certFile` and `keyFile`. You can also put the
files in the repository, and give their path under `/etc/traefik/`.

This works, but anyone who can read the repository gets the private key. This
includes each clone, fork and backup of the repository. Use
[SOPS](#2-sops-in-git) instead: the rotation is the same commit, and the key
stays encrypted.

## Do not use local ACME with HTTP-01

Traefik can get certificates from an ACME CA with a local resolver. Do not use
it behind the load balancer:

- The CA sends the HTTP-01 challenge to the load balancer. The load balancer
  can send it to another VM, which does not know the challenge.
- Each VM gets its own certificate.

The appliance also refuses `certificatesResolvers` today.

## What Traefik cannot do

- Traefik Proxy has no integration with a secret manager. On the appliance,
  Traefik reads a certificate from the dynamic configuration only: a file path
  or inline PEM.
- Traefik Hub uses Vault only for ACME: as the storage of `distributedAcme`,
  and with Vault PKI as the CA. It does not read certificates that are already
  issued from the Vault KV secrets engine.

Thus, for a certificate that you buy or that your team issues, use method 2 or
method 3.
