# Appliance parameters

The appliance reads one `#cloud-config` document from the user-data of the
platform. Give one document, not a multipart MIME message. On AHV, the base64
form of the document must be 32000 bytes or less.

## A complete example

```yaml
#cloud-config
hostname: edge-1

users:
  - name: ops
    sudo: ALL=(ALL) NOPASSWD:ALL
    ssh_authorized_keys:
      - ssh-ed25519 AAAA... ops@example.org
  - name: viewer
    ssh_authorized_keys:
      - ssh-ed25519 AAAA... viewer@example.org

write_files:
  - path: /var/lib/appliance/secrets/edge.crt
    content: |
      -----BEGIN CERTIFICATE-----
      ...
  - path: /var/lib/appliance/secrets/edge.key
    content: |
      -----BEGIN PRIVATE KEY-----
      ...

traefik_appliance:
  version: 1
  network:
    address: 10.0.0.10/24
    gateway: 10.0.0.1
    dns: [10.0.0.2]
    search: [corp.example]
    routes:
      - { to: 172.16.0.0/12, via: 10.0.0.254 }
  ntp: [ntp.corp.example]
  ca_bundle: |
    -----BEGIN CERTIFICATE-----
    ...
  proxy:
    url: http://proxy.corp.example:3128
    no_proxy: [10.0.0.0/8, .corp.example]
  config:
    source: git
    git:
      url: https://git.corp.example/edge/traefik-configs.git
      ref: main
      path: sites/eu-edge
      period: 60s
      auth:
        token: "<a read-only token>"
  traefik:
    hub_token: "<a Traefik Hub token>"
    shutdown_timeout: 30s
  otlp:
    endpoint: https://otel.corp.example:4318
    headers:
      Authorization: "Bearer <a token>"
    resource_attributes:
      deployment.environment: prod
```

A dynamic file in Git then uses the certificate:

```yaml
# sites/eu-edge/dynamic/tls.yaml
tls:
  certificates:
    - certFile: /etc/traefik/secrets/edge.crt
      keyFile: /etc/traefik/secrets/edge.key
```

## Git over SSH

```yaml
traefik_appliance:
  version: 1
  config:
    source: git
    git:
      url: git@git.corp.example:edge/traefik-configs.git
      auth:
        ssh_key: |
          -----BEGIN OPENSSH PRIVATE KEY-----
          ...
        known_hosts: "git.corp.example ssh-ed25519 AAAA..."
```

## Validation rules

At the first boot, the appliance validates the key against
[the schema](../schema/traefik-appliance.v1.json) and these rules:

- An unknown key, a missing required key, or an unknown `version` is invalid.
- `config.git.url` starts with `https://`, `http://`, `git://`, `file://` or
  `ssh://`, or has the form `user@host:path`.
- `config.git.path` is a relative path inside the repository.
- `config.git.auth.token` needs an `https://` URL.
- `config.git.auth.ssh_key` needs an SSH URL and `config.git.auth.known_hosts`.
- `config.git.auth.token` and `config.git.auth.ssh_key` together are invalid.
- `network.address` is an IPv4 or IPv6 address with a prefix length. The other
  addresses are IP addresses.
- A duration is a number and a unit: `ms`, `s`, `m` or `h`.

## Who uses `proxy` and `ca_bundle`

| Consumer | `proxy` | `ca_bundle` |
| --- | --- | --- |
| git-sync (Git over HTTPS) | yes | yes |
| Traefik: the Hub platform, OTLP | no | yes |
| Traefik: the backends | no | yes |
| Host tools | no | yes |

Traefik does not get the proxy. Go programs send all HTTP traffic through a proxy
from the environment, and this includes the traffic to the backends.

## Where the secrets are

The Hub token, the Git credential, the OTLP headers and the files of
`write_files` have copies in these places:

- the VM specification in the hypervisor, and the config drive;
- the cloud-init cache in `/var/lib/cloud/`;
- `/var/lib/appliance/params.json` (mode 0600);
- the token and key files under `/var/lib/appliance/`;
- the OTLP headers also in the merged static file of each snapshot (mode 0640,
  group `traefik`).

Keep the OpenTofu state encrypted. Access to the VM in the hypervisor is access
to its secrets. To change a secret, deploy a new VM.

## cloud-init settings of the image

The image sets these cloud-init settings:

- `disable_root: true`, and no default user;
- no `set-passwords` and no `ca-certs` module;
- `datasource_list: [ConfigDrive, NoCloud]`;
- the cloud-init network configuration is disabled. The appliance applies the
  network from `traefik_appliance.network`.

cloud-init reports a schema warning for the key `traefik_appliance`, because the
key is not in the cloud-init schema. This is expected.
