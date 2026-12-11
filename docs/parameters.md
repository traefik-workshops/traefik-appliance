# Parameters

Each VM reads one `#cloud-config` document at its first boot. The platform
passes it as user-data: on AHV, in the guest customization of the VM. The
appliance validates the `traefik_appliance` key, stores it in
`/var/lib/appliance/params.json`, and uses that copy at every later boot. To
change a parameter, deploy a new VM.

## The document

Give one YAML document. The appliance does not read a multipart MIME message.
AHV accepts at most 32000 bytes of user-data in base64.

[schema/traefik-appliance.v1.json](https://github.com/traefik-workshops/traefik-appliance/blob/main/schema/traefik-appliance.v1.json)
defines the `traefik_appliance` key. The smallest document:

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

[Examples](examples/README.md#cloud-init-documents) has a document for Traefik
Hub, a static network, Git over SSH, an HTTP proxy with a private certificate
authority (CA), SOPS and TLS files, and
[one with every parameter](examples/cloud-config/all-parameters.yaml).

## Keys

`version` is required, and `1` is the only value. Inside version 1, a new
release only adds optional keys, so a document that a release accepts stays
valid for the later releases. An older release can refuse a key that a later
release added: check the document before you roll back to an older version.

A duration is a whole number and a unit: `ms`, `s`, `m` or `h`.

### Network

| Key | Default | Example | Use |
| --- | --- | --- | --- |
| `network.address` | DHCP | `192.0.2.10/25` | A static address with its prefix length. |
| `network.gateway` | none | `192.0.2.1` | The default gateway. Used only with `network.address`. |
| `network.dns` | none | `[192.0.2.2]` | DNS servers. With DHCP, the VM also uses the DNS servers from DHCP. |
| `network.search` | none | `[example.org]` | DNS search domains. |
| `network.routes` | none | `[{to: 192.0.2.128/25, via: 192.0.2.126}]` | Extra routes. |
| `ntp` | from DHCP, else the NixOS defaults | `[ntp.example.org]` | NTP servers. They replace the NixOS defaults. With DHCP, the VM also uses the NTP servers from DHCP. |

### Proxy and CA certificates

| Key | Default | Example | Use |
| --- | --- | --- | --- |
| `ca_bundle` | none | PEM text | Extra CA certificates. |
| `proxy.url` | none | `http://proxy.example.org:3128` | An HTTP proxy, for Git only. |
| `proxy.no_proxy` | none | `[192.0.2.0/24, .internal.example.org]` | Hosts that Git reaches without the proxy. |

Who uses them:

| Consumer | `proxy` | `ca_bundle` |
| --- | --- | --- |
| git-sync (Git over HTTPS) | yes | yes |
| Traefik: the Hub platform, OTLP | no | yes |
| Traefik: the backends | no | yes |
| Host tools | no | yes |

The appliance does not give the proxy to Traefik, because Traefik would then
send its backend traffic through it too. Traefik Hub therefore needs a direct
route to the Hub platform.

### Configuration source

| Key | Default | Example | Use |
| --- | --- | --- | --- |
| `config.source` | required | `git` | The configuration source. `git` is the only value. |
| `config.git.url` | required | `https://git.example.org/edge/traefik-configs.git` | The configuration repository. |
| `config.git.ref` | the default branch | `main` | A branch, a tag or a commit. |
| `config.git.path` | the repository root | `sites/edge` | The directory of the configuration in the repository. |
| `config.git.period` | `60s` | `30s` | How often git-sync fetches. |
| `config.git.auth.token` | none | a token | A token for an `https://` URL. Git sends it with the user name `appliance`. |
| `config.git.auth.ssh_key` | none | PEM text | An SSH private key for an SSH URL. |
| `config.git.auth.known_hosts` | none | `git.example.org ssh-ed25519 AAAA...` | The host key of the Git server. Required with `ssh_key`. |
| `config.git.sops.age_key` | none | `AGE-SECRET-KEY-1...` | The age key that decrypts the SOPS files of the repository. See below. |

`config.git.sops.age_key` takes a post-quantum key (`AGE-SECRET-KEY-PQ-1...`)
or an X25519 key (`AGE-SECRET-KEY-1...`), and needs a release after
`v0.1.0-alpha.3`. See [SOPS in Git](certificates.md#sops-in-git).

### Traefik

| Key | Default | Example | Use |
| --- | --- | --- | --- |
| `traefik.hub_token` | none | a token | Runs Traefik Hub instead of Traefik Proxy. See [Who to trust with a Hub token](configuration.md#who-to-trust-with-a-hub-token). |
| `traefik.shutdown_timeout` | `30s` | `45s` | How long open requests get when Traefik stops. |

### OTLP

| Key | Default | Example | Use |
| --- | --- | --- | --- |
| `otlp.endpoint` | none | `https://otel.example.org:4318` | An OTLP/HTTP endpoint for the metrics, logs and access logs of Traefik. |
| `otlp.headers` | none | `{Authorization: "Bearer ..."}` | Headers for the OTLP requests. |
| `otlp.resource_attributes` | none | `{deployment.environment: prod}` | Resource attributes for each signal. |

OTLP carries what Traefik exports. The appliance services (the apply step, the
gate, git-sync) write to the journal only: see
[Operations](operations.md#on-the-vm).

## cloud-init keys

The appliance tests these cloud-init keys: `hostname`, `users` with
`ssh_authorized_keys` and `sudo`, and `write_files`. Other modules of the
image, such as `runcmd`, run but have no test.

Root cannot log in, no user has a password, and SSH refuses password logins.
A user therefore needs `NOPASSWD` to use sudo, and each SSH key of that user
is root on the VM. A user without a sudo rule can log in and read the files
that are open to all users.

The image sets these cloud-init options:

- `disable_root: true`, and no default user;
- no `set-passwords` and no `ca-certs` module;
- `datasource_list: [ConfigDrive, NoCloud]`. The tests use ConfigDrive;
- no cloud-init network configuration. The appliance applies
  `traefik_appliance.network` itself.

cloud-init logs a schema warning for `traefik_appliance`, a key that its
schema does not know. You can ignore it.

At first boot the network starts with DHCP, and the appliance switches to the
static address after cloud-init has read the document. On a subnet without
DHCP, that first boot waits for the network timeout of systemd before it gets
there. Later boots apply the static address before the network starts.

## Validation

At first boot, the appliance checks the key against the schema and these
rules:

- An unknown key, a missing required key or an unknown `version` is invalid.
- `config.git.url` starts with `https://`, `http://`, `git://`, `file://` or
  `ssh://`, or has the form `user@host:path`. Prefer `https://` or SSH: with
  `http://` and `git://`, nothing authenticates the server.
- `config.git.path` is a relative path inside the repository.
- `config.git.auth.token` needs an `https://` URL.
- `config.git.auth.ssh_key` needs an SSH URL and `known_hosts`.
- `token` and `ssh_key` together are invalid.
- `network.address` is an IPv4 or IPv6 address with a prefix length.
- `network.routes[].to` is a network; a bare address counts as a /32 or /128.
  The other addresses are IP addresses.
- `proxy.url` and `otlp.endpoint` start with `http://` or `https://`. With
  `http://`, the OTLP headers travel in clear text.
- `config.git.sops.age_key` is one age secret key.

### Invalid parameters

With invalid parameters, the appliance starts neither git-sync nor Traefik,
the gate stays closed, and the network uses DHCP. The serial console and the
journal show one line with the key and the rule, never the value:

```text
appliance: invalid parameters: config.git.auth.token: needs an https:// URL
```

The apply step then writes
`appliance-apply: there are no valid parameters, so there is nothing to apply`
about once a minute.

`/var/lib/appliance/params.error` holds the key and the rule.
`appliance-params.service` still ends without an error, so
`systemctl --failed` lists nothing.

### Check a document before you deploy it

The validator runs on any machine with Python 3.11 or later, PyYAML and
jsonschema. From the root of this repository:

```sh
python3 -m venv /tmp/appliance-venv
/tmp/appliance-venv/bin/pip install pyyaml jsonschema
PYTHONPATH=src /tmp/appliance-venv/bin/python -c 'import sys; from appliance import params; params.validate(params.load_user_data(open(sys.argv[1]).read())); print("valid")' cloud-config.yaml
```

For an invalid document, the last line names the key and the rule:

```text
appliance.params.ParamsError: config.git.auth.token: needs an https:// URL
```

Replace the placeholders first: `AGE-SECRET-KEY-1...` is not a valid key, and
the validator refuses it. The validator checks only `traefik_appliance`. For
the AHV size limit, count the bytes of the base64 form:

```sh
base64 < cloud-config.yaml | tr -d '\n' | wc -c
```

## Where the secrets are

The secrets of the document are the Hub token, the Git credential, the age key,
the OTLP headers, a proxy URL with credentials, and the files of
`write_files`. They have copies in these places:

- the VM specification in the hypervisor, and the config drive;
- the OpenTofu state, when OpenTofu creates the VMs;
- `/var/lib/cloud/`, the cloud-init cache;
- `/var/lib/appliance/params.json` and `settings.json` (0600, root);
- `/var/lib/appliance/git-sync.env` (0600, root), with the proxy URL;
- `/var/lib/appliance/sops-age-key` (0600, root);
- `/var/lib/appliance/git-secret/` (0640, group `appliance-git`), with the
  token or the SSH key;
- `/var/lib/appliance/secrets/` (0640, group `traefik`), with the Hub token and
  the `write_files` files;
- in each kept snapshot: the merged static file with the OTLP headers, and the
  decrypted SOPS files (0640, group `traefik`).

The appliance keeps the 5 newest snapshots, plus the last good one and the
live one when they are older. Root on the VM can read every copy on the VM,
and anyone with access to the VM in the hypervisor can read them all. The
Traefik process cannot read the age key, the Git credential or `params.json`.

To change a secret, deploy new VMs. For the OpenTofu state, see
[Credentials](nutanix.md#credentials).
