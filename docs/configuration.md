# The configuration repository

The appliance reads the Traefik configuration from a Git repository. This page
tells you how to lay out the repository, which keys you can use, and what
occurs to each commit.

- [Layout](#layout)
- [What the appliance sets in the static file](#what-the-appliance-sets-in-the-static-file)
- [Allowed static keys](#allowed-static-keys)
- [Reserved names](#reserved-names)
- [Response headers](#response-headers)
- [How a commit goes live](#how-a-commit-goes-live)
- [The readiness gate](#the-readiness-gate)

## Layout

Keep this layout in the directory `config.git.path` of the repository:

```text
static/traefik.yaml   # the static configuration, required
dynamic/              # the file provider directory, with its subdirectories
...                   # other files, for example a CA certificate
```

[The example repository](examples/README.md#a-configuration-repository) is a complete example.

The directory `config.git.path` must exist in the commit, and
`static/traefik.yaml` must not be a symbolic link. Else the appliance refuses
the commit.

Traefik reads the files of the live revision under `/etc/traefik/`. For
example, Traefik reads `dynamic/app.yaml` as `/etc/traefik/dynamic/app.yaml`.

Traefik reads the files that cloud-init writes in `/var/lib/appliance/secrets/`
as `/etc/traefik/secrets/<name>`.

A file in `dynamic/` with a name that ends in `.sops.yaml` or `.sops.yml` is a
file that SOPS encrypts. [Certificates](certificates.md#2-sops-in-git) tells you
how to use it.

## What the appliance sets in the static file

The appliance merges your static file with its own values. It replaces these
values, in each spelling:

- the entry point `appliance` on `127.0.0.1:9180`, and `ping` on it with
  `manualRouting: true`. To answer health checks on an entry point of your
  own, add a router to the service `ping@internal`;
- the file provider: the directory `/etc/traefik/dynamic`, with `watch: false`;
- `transport.lifeCycle.graceTimeOut` on each entry point, from
  `traefik.shutdown_timeout`;
- `hub.tokenFilePath`, with a Hub token. The appliance removes `hub.token`;
- OTLP for metrics, logs and access logs, with `otlp`.

If no entry point sets `asDefault`, the appliance sets `asDefault: true` on each
entry point that is not UDP.

## Allowed static keys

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
secrets.

Thus ACME is not available. [Certificates](certificates.md) tells you how to
add certificates.

The value of each top-level key must be a mapping. The appliance also refuses
two keys that differ only in case. In the static file and in the dynamic files,
it refuses a key that is not ASCII text. An example is a key with the tag
`!!binary`. The refusal reason names the key.

## Reserved names

The appliance refuses a commit that uses one of these names:

- the directory `dynamic/!appliance/`, and each name in `dynamic/` that sorts
  before it in byte order. Examples are a name that starts with a space, and
  the name `!a.yaml`. Traefik reads the dynamic files in byte order and keeps the first
  definition of a name. Thus the file of the appliance must come first;
- the top-level names `secrets` and `traefik.yaml`;
- the middleware `appliance`, the router `appliance-revision` and the entry
  point `appliance`;
- a symbolic link that points out of the configuration directory, to a path
  that does not exist, or to a reserved path.

## Response headers

Use the middleware `appliance@file` on a router or on an entry point. It adds
these response headers:

| Header | Value |
| --- | --- |
| `X-Appliance-Node` | The host name of the virtual machine (VM). |
| `X-Appliance-Version` | The appliance version. |
| `X-Appliance-Config-Revision` | The commit that Traefik serves. |
| `X-Appliance-Config-Pending` | A commit that waits for a new VM, if any. |
| `X-Appliance-Config-Refused` | The last refused commit, if any. |

The headers tell you which commit each VM serves:

```sh
curl -sI https://app.example.org/ | grep -i '^x-appliance'
```

## How a commit goes live

git-sync fetches the repository one time in each `config.git.period`. For each
new commit, the appliance decrypts the SOPS files, checks the commit, and
compares its static file with the static file that Traefik runs. Then one of
these results occurs:

- **Dynamic change.** The static file is the same as the static file that
  Traefik runs. The appliance makes the commit live and sends SIGHUP to Traefik.
  It does not restart Traefik, unless Traefik is stopped.
- **Static change.** The static file is different. The VM continues to serve
  its revision and shows the commit in `X-Appliance-Config-Pending`. A reboot
  does not apply it. A new VM applies it. Each later commit also waits for a new
  VM, until the static file is the same again. The appliance compares the decoded
  files, so a comment or a new key order is not a change.
- **Refused commit.** The appliance refuses a commit that fails its checks, or
  that Traefik does not load within 15 s. The VM continues to serve the last
  good revision and shows the commit in `X-Appliance-Config-Refused`.

On a new VM, the first commit starts Traefik. If Traefik does not load it within
60 s, the appliance refuses it. Without a good revision, Traefik stays stopped
and the gate stays closed.

One commit reaches every VM of a set within one `period`. To limit the effect of
a wrong commit, give each set its own `ref`. Let a canary set follow the branch
first.

## The readiness gate

The firewall accepts SSH, DHCP replies, ICMP and loopback traffic. It sends all
other new connections through a gate.

Each second, the gate asks Traefik for the revision on the entry point
`appliance`. The gate opens after 3 good answers in a row, and closes after 3
failed answers. It also closes when the gate service stops.

When the gate is closed, a new TCP connection gets a reset. Thus a load balancer
with a TCP health check sends traffic only to a VM whose Traefik serves a
complete configuration.
