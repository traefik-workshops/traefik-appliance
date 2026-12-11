# Appliance parameters

The appliance reads its parameters from one `#cloud-config` document: the
user-data of the platform. It reads them at the first boot, validates them, and
stores them. To change a parameter, deploy a new virtual machine (VM).

- [The document](#the-document)
- [Parameters](#parameters)
- [cloud-init keys](#cloud-init-keys)
- [Validation](#validation)
- [Who uses `proxy` and `ca_bundle`](#who-uses-proxy-and-ca_bundle)
- [Where the secrets are](#where-the-secrets-are)

## The document

Give one document, not a multipart MIME message. On AHV, the base64 form of the
document must be 32000 bytes or less.

The key `traefik_appliance` holds the appliance parameters. The file
[schema/traefik-appliance.v1.json](https://github.com/traefik-workshops/traefik-appliance/blob/main/schema/traefik-appliance.v1.json) defines
it. This is the smallest document:

```yaml
#cloud-config
hostname: edge-1

users:
  - name: ops
    sudo: ALL=(ALL) NOPASSWD:ALL
    ssh_authorized_keys:
      - ssh-ed25519 AAAA... ops@example.org

traefik_appliance:
  version: 1
  config:
    source: git
    git:
      url: https://git.example.org/edge/traefik-configs.git
```

[Examples](examples/README.md#cloud-init-documents) has a document for each
frequent task: Traefik Hub, a static network, Git over SSH, an HTTP proxy, a
private certificate authority (CA), SOPS, and TLS files. It also has
[a document with each parameter](examples/cloud-config/all-parameters.yaml).

## Parameters

| Key | Default | Example | Use |
| --- | --- | --- | --- |
| `version` | required | `1` | The schema version. |
| `network.address` | DHCP | `192.0.2.10/25` | A static IP address with its prefix length. |
| `network.gateway` | none | `192.0.2.1` | The default gateway for a static address. |
| `network.dns` | none | `[192.0.2.2]` | DNS servers. |
| `network.search` | none | `[example.org]` | DNS search domains. |
| `network.routes` | none | `[{to: 192.0.2.128/25, via: 192.0.2.126}]` | More routes. |
| `ntp` | DHCP or the default servers | `[ntp.example.org]` | NTP servers. |
| `ca_bundle` | none | PEM text | More CA certificates for Git, Traefik and the host tools. |
| `proxy.url` | none | `http://proxy.example.org:3128` | An HTTP proxy for Git only. |
| `proxy.no_proxy` | none | `[192.0.2.0/24, .internal.example.org]` | Hosts that Git reaches without the proxy. |
| `config.source` | required | `git` | The configuration source. `git` is the only value. |
| `config.git.url` | required | `https://git.example.org/edge/traefik-configs.git` | The repository. |
| `config.git.ref` | the default branch | `main` | A branch, a tag or a commit. |
| `config.git.path` | the repository root | `sites/edge` | The directory of the configuration in the repository. |
| `config.git.period` | `60s` | `30s` | The time between two syncs. |
| `config.git.auth.token` | none | a token | A token for an `https://` URL. Git sends it with the user name `appliance`. |
| `config.git.auth.ssh_key` | none | PEM text | An SSH private key for an SSH URL. |
| `config.git.auth.known_hosts` | none | `git.example.org ssh-ed25519 AAAA...` | Required with `ssh_key`. |
| `config.git.sops.age_key` | none | `AGE-SECRET-KEY-PQ-1...` | The age key that decrypts the SOPS files of the repository: a post-quantum key (`AGE-SECRET-KEY-PQ-1`) or an X25519 key (`AGE-SECRET-KEY-1`). Necessary if `sops` is set. See [Certificates](certificates.md#2-sops-in-git). |
| `traefik.hub_token` | none | a token | Selects Traefik Hub. |
| `traefik.shutdown_timeout` | `30s` | `45s` | The time that open requests get at a shutdown. |
| `otlp.endpoint` | none | `https://otel.example.org:4318` | The OTLP/HTTP endpoint for logs, access logs and metrics. |
| `otlp.headers` | none | `{Authorization: "Bearer ..."}` | Headers for the OTLP requests. |
| `otlp.resource_attributes` | none | `{deployment.environment: prod}` | Resource attributes for each signal. |

A duration is a number and a unit: `ms`, `s`, `m` or `h`.

## cloud-init keys

The appliance supports and tests these cloud-init keys: `hostname`, `users` (with
`ssh_authorized_keys` and `sudo`) and `write_files`. Other keys can work, but the
appliance does not test them. Root cannot log in. The image gives no user a
password, and SSH refuses password logins.

The image sets these cloud-init settings:

- `disable_root: true`, and no default user;
- no `set-passwords` and no `ca-certs` module;
- `datasource_list: [ConfigDrive, NoCloud]`;
- the cloud-init network configuration is disabled. The appliance applies the
  network from `traefik_appliance.network`.

cloud-init reports a schema warning for the key `traefik_appliance`, because the
key is not in the cloud-init schema. This is expected.

## Validation

At the first boot, the appliance validates the key against
[the schema](https://github.com/traefik-workshops/traefik-appliance/blob/main/schema/traefik-appliance.v1.json) and these rules:

- An unknown key, a missing required key, or an unknown `version` is invalid.
- `config.git.url` starts with `https://`, `http://`, `git://`, `file://` or
  `ssh://`, or has the form `user@host:path`.
- `config.git.path` is a relative path inside the repository.
- `config.git.auth.token` needs an `https://` URL.
- `config.git.auth.ssh_key` needs an SSH URL and `config.git.auth.known_hosts`.
- `config.git.auth.token` and `config.git.auth.ssh_key` together are invalid.
- `network.address` is an IPv4 or IPv6 address with a prefix length.
- `network.routes[].to` is a network with a prefix length. The other addresses
  are IP addresses.
- `proxy.url` and `otlp.endpoint` start with `http://` or `https://`.
- A duration is a number and a unit: `ms`, `s`, `m` or `h`.

### Invalid parameters

If the parameters are not valid, the appliance does not start Traefik, the gate
stays closed, and the network uses DHCP. The console and the journal show one
line that names the key and the rule, for example:

```text
appliance: invalid parameters: config.git.auth.token: needs an https:// URL
```

The message never shows a value.

### Check a document before you deploy it

The validator of the appliance runs on your computer too. It needs Python 3.11
or later, with PyYAML and jsonschema. Run these commands in the root of this
repository:

```sh
python3 -m venv /tmp/appliance-venv
/tmp/appliance-venv/bin/pip install pyyaml jsonschema
PYTHONPATH=src /tmp/appliance-venv/bin/python -c 'import sys; from appliance import params; params.validate(params.load_user_data(open(sys.argv[1]).read())); print("valid")' cloud-config.yaml
```

For an invalid document, the last line names the key and the rule:

```text
appliance.params.ParamsError: config.git.auth.token: needs an https:// URL
```

The validator checks only the key `traefik_appliance`. To check the size limit
of AHV, count the bytes of the base64 form:

```sh
base64 < cloud-config.yaml | tr -d '\n' | wc -c
```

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

The Hub token, the Git credential, the age key, the OTLP headers and the files of
`write_files` have copies in these places:

- the VM specification in the hypervisor, and the config drive;
- the cloud-init cache in `/var/lib/cloud/`;
- `/var/lib/appliance/params.json` (mode 0600);
- the token and key files under `/var/lib/appliance/`;
- the OTLP headers also in the merged static file of each snapshot (mode 0640,
  group `traefik`).

Keep the OpenTofu state encrypted. Access to the VM in the hypervisor is access
to its secrets. To change a secret, deploy a new VM.
