# Traefik appliance

The Traefik appliance is a virtual machine (VM) image that runs Traefik. You
import the image, give one cloud-init document, and get Traefik that runs. The
Traefik configuration comes from Git.

- One appliance version is one fixed set of software: NixOS, Traefik Hub,
  Traefik Proxy and git-sync. The build uses pinned inputs only.
- The VM does not need a container registry or a package repository.
- With a Traefik Hub token, the VM runs Traefik Hub. Without a token, it runs
  Traefik Proxy.
- A Git commit that changes only the dynamic configuration goes live with no
  failed requests and no restart.
- A firewall gate opens the entry points only while Traefik serves a complete
  configuration.

Nutanix AHV is the first platform. See [docs/nutanix.md](docs/nutanix.md) for the
OpenTofu modules that deploy a set of appliances behind a Flow load balancer.

## Quick start on Nutanix AHV

1. Upload the qcow2 file of a release to Prism Central. Compare its SHA-256 with
   the `SHA256SUMS` file of the release.
2. Create a VM from the image: 2 vCPU, 2 GiB of memory, a disk of 20 GiB or more,
   one network interface, and legacy BIOS boot. Add a serial port to see the
   console messages.
3. Put a `#cloud-config` document in the guest customization of the VM. This is
   the smallest document:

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

4. Start the VM. The appliance syncs the repository, starts Traefik, and opens
   the gate when Traefik answers.

[docs/parameters.md](docs/parameters.md) has a complete example document.

## Parameters

The key `traefik_appliance` holds the appliance parameters. The file
[schema/traefik-appliance.v1.json](schema/traefik-appliance.v1.json) defines it.

| Key | Default | Example | Use |
| --- | --- | --- | --- |
| `version` | required | `1` | The schema version. |
| `network.address` | DHCP | `10.0.0.10/24` | A static IPv4 address with its prefix length. |
| `network.gateway` | none | `10.0.0.1` | The default gateway for a static address. |
| `network.dns` | none | `[10.0.0.2]` | DNS servers. |
| `network.search` | none | `[corp.example]` | DNS search domains. |
| `network.routes` | none | `[{to: 172.16.0.0/12, via: 10.0.0.254}]` | More routes. |
| `ntp` | DHCP or the default servers | `[ntp.corp.example]` | NTP servers. |
| `ca_bundle` | none | PEM text | More CA certificates for Git, Traefik and the host tools. |
| `proxy.url` | none | `http://proxy.corp:3128` | An HTTP proxy for Git only. |
| `proxy.no_proxy` | none | `[10.0.0.0/8, .corp.example]` | Hosts that Git reaches without the proxy. |
| `config.source` | required | `git` | The configuration source. `git` is the only value. |
| `config.git.url` | required | `https://git.example.org/edge/conf.git` | The repository. |
| `config.git.ref` | the default branch | `main` | A branch, a tag or a commit. |
| `config.git.path` | the repository root | `sites/eu-edge` | The directory of the configuration in the repository. |
| `config.git.period` | `60s` | `30s` | The time between two syncs. |
| `config.git.auth.token` | none | a token | A token for an `https://` URL. |
| `config.git.auth.ssh_key` | none | PEM text | An SSH private key for an SSH URL. |
| `config.git.auth.known_hosts` | none | `git.example.org ssh-ed25519 AAAA...` | Required with `ssh_key`. |
| `traefik.hub_token` | none | a token | Selects Traefik Hub. |
| `traefik.shutdown_timeout` | `30s` | `45s` | The time that open requests get at a shutdown. |
| `otlp.endpoint` | none | `https://otel.corp:4318` | The OTLP/HTTP endpoint for logs, access logs and metrics. |
| `otlp.headers` | none | `{Authorization: "Bearer ..."}` | Headers for the OTLP requests. |
| `otlp.resource_attributes` | none | `{deployment.environment: prod}` | Resource attributes for each signal. |

A duration is a number and a unit: `ms`, `s`, `m` or `h`.

The appliance reads the parameters at the first boot and stores them. To change
a parameter, deploy a new VM.

The appliance supports and tests these cloud-init keys: `hostname`, `users` (with
`ssh_authorized_keys` and `sudo`) and `write_files`. Other keys can work, but the
appliance does not test them. Root cannot log in, and no user has a password.

### Invalid parameters

If the parameters are not valid, the appliance does not start Traefik, the gate
stays closed, and the network uses DHCP. The console and the journal show one
line that names the key and the rule, for example:

```text
appliance: invalid parameters: config.git.auth.token: needs an https:// URL
```

The message never shows a value.

## The configuration repository

Keep this layout under `config.git.path`:

```text
static/traefik.yaml   # the static configuration, required
dynamic/              # the file provider directory, with its subdirectories
...                   # other files, for example certificates
```

Traefik reads the files under `/etc/traefik/`. Put the TLS keys and other secret
files in `/var/lib/appliance/secrets/` with the cloud-init key `write_files`.
Traefik reads them as `/etc/traefik/secrets/<name>`.

The appliance replaces these values of the static file, in each spelling:

- the entry point `appliance` on `127.0.0.1:9180`, and `ping` on it with
  `manualRouting: true`. To answer health checks on an entry point of your
  own, add a router to the service `ping@internal`;
- the file provider: the directory `/etc/traefik/dynamic`, with `watch: false`;
- `transport.lifeCycle.graceTimeOut` on each entry point, from
  `traefik.shutdown_timeout`;
- `hub.tokenFilePath`, with a Hub token;
- OTLP for metrics, logs and access logs, with `otlp`.

### Allowed static keys

Traefik reads static keys without case, so the appliance compares them in lower
case. The static file can use these top-level keys:

| Key | Rule |
| --- | --- |
| `global`, `serversTransport`, `tcpServersTransport`, `metrics`, `tracing`, `hostResolver`, `core` | Allowed. |
| `entryPoints` | Allowed. The name `appliance` is reserved. |
| `providers` | Only `providersThrottleDuration` and `file`. The appliance replaces `file`. |
| `api` | Allowed, but not `api.insecure`. |
| `ping` | Allowed. The appliance replaces it. |
| `log`, `accessLog` | Allowed, but not `filePath`. Traefik writes to the journal. |
| `hub` | Only with a Hub token. The appliance replaces `tokenFilePath`. `platformUrl` is refused. |
| `experimental` | Only `otlpLogs`. |

The appliance refuses every other key, for example `certificatesResolvers`,
`ocsp`, `spiffe`, `experimental.plugins`, `experimental.localPlugins` and the
providers other than `file`. These keys give network access at run time, shared
state that Traefik writes, or code that runs inside Traefik and can read the
secrets. ACME is not available: give each certificate in `write_files`.

The value of each top-level key must be a mapping. The appliance also refuses
two keys that differ only in case. In the static file and in the dynamic files,
it refuses a key that is not ASCII text, for example a key with the tag
`!!binary`. The refusal reason names the key.

### Reserved names

The appliance refuses a commit that uses one of these names:

- the directory `dynamic/!appliance/`, and each name in `dynamic/` that sorts
  before it in byte order, for example a name that starts with a space or with
  `!a`. Traefik reads the dynamic files in byte order and keeps the first
  definition of a name, so the file of the appliance must come first;
- the top-level names `secrets` and `traefik.yaml`;
- the middleware `appliance`, the router `appliance-revision` and the entry
  point `appliance`;
- a symbolic link that points out of the configuration directory, to a path
  that does not exist, or to a reserved path.

### Response headers

Use the middleware `appliance@file` on a router or on an entry point. It adds
these response headers:

| Header | Value |
| --- | --- |
| `X-Appliance-Node` | The host name of the VM. |
| `X-Appliance-Version` | The appliance version. |
| `X-Appliance-Config-Revision` | The commit that Traefik serves. |
| `X-Appliance-Config-Pending` | A commit that waits for a new VM, if any. |
| `X-Appliance-Config-Refused` | The last refused commit, if any. |

## How a commit goes live

- **Dynamic change.** The static file is the same as the static file that
  Traefik runs. The appliance makes the commit live and sends SIGHUP to Traefik.
  It does not restart Traefik.
- **Static change.** The static file is different. The VM continues to serve
  its revision and shows the commit in `X-Appliance-Config-Pending`. A reboot
  does not apply it. A new VM applies it. Each later commit also waits for a new
  VM, until the static file is the same again. The appliance compares the decoded
  files, so a comment or a new key order is not a change.
- **Refused commit.** The appliance refuses a commit that fails its checks, or
  that Traefik does not load within 15 s. The VM continues to serve the last
  good revision and shows the commit in `X-Appliance-Config-Refused`.

One commit reaches every VM of a set within one `period`. To limit the effect of
a wrong commit, give each set its own `ref`, and let a canary set follow the
branch first.

## The readiness gate

The firewall accepts SSH, DHCP replies, ICMP and loopback traffic. It sends all
other new connections through a gate. The gate opens after 3 good answers of the
revision probe in a row, and closes after 3 failed answers. It also closes when
the gate service stops. When the gate is closed, a new TCP connection gets a
reset. A load balancer with a TCP health check thus sends traffic only to a VM
whose Traefik serves a complete configuration.

## Limits

- A static change needs a new VM.
- A change of parameters needs a new VM.
- The appliance checks that each file decodes. It does not check that each router
  refers to a service that exists.
- The base64 form of the user-data on AHV must be 32000 bytes or less. A large
  certificate chain can be too long.
- The secrets in the user-data have copies in the hypervisor and on the VM. Root
  on the VM and the users of the hypervisor with access to the VM can read them.
- One Git fetch for each VM in each `period`.
- The appliance keeps the 5 newest snapshots and the last good one.

## Build and test

Build on an x86_64 Linux host with Nix, flakes and KVM:

```sh
nix build .#qcow2                      # the AHV image
nix flake check                        # unit tests and VM tests
scripts/release.sh out/                # the image, SHA256SUMS and the release notes
```

## Releases

A person releases a version with the tag `v<VERSION>`. Then
`.github/workflows/release.yml` builds the image and publishes it with
`SHA256SUMS` and the release notes. A tag with a `-`, such as `v0.1.0-alpha.3`,
gives a pre-release.

Each day, `.github/workflows/update.yml` looks for a new release of Traefik
Proxy, Traefik Hub and git-sync in the same major version. When it finds one, it
pins the image, updates nixpkgs, runs all checks, increments `VERSION`, and
publishes a new release. A new major version needs a person. To test the update
without a release, start the workflow by hand: `dry_run` is the default there.

The release notes list:

- the components that changed since the previous release, with links to their
  release notes, and the commits;
- the published Traefik Proxy advisories that the release fixes, and the ones
  that still affect it;
- the known vulnerabilities that govulncheck finds in the three binaries.

Traefik Hub has no public advisory list, and nothing scans the OS packages.

`nix/images.nix` pins each container image by digest, and `flake.lock` pins
nixpkgs.
