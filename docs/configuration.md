# Configuration repository

The Traefik configuration of the appliance is a Git repository: one static
file and a directory of dynamic files. Each VM fetches the repository on its
own, checks each new commit, and then applies it, holds it for a new VM, or
refuses it.

## Layout

Put this layout in the directory `config.git.path` of the repository:

```text
static/traefik.yaml   # the static configuration, required
dynamic/              # the file provider directory, subdirectories included
...                   # other files, for example a CA certificate
```

[The example repository](examples/README.md#a-configuration-repository) is a
complete one.

The appliance refuses a commit in which `config.git.path` does not exist, or in
which `static/traefik.yaml` is a symbolic link.

Traefik sees the live revision under `/etc/traefik/`: `dynamic/app.yaml`
becomes `/etc/traefik/dynamic/app.yaml`. The files that cloud-init writes to
`/var/lib/appliance/secrets/` appear as `/etc/traefik/secrets/<name>`.

A file in `dynamic/` whose name ends in `.sops.yaml` or `.sops.yml` is a SOPS
file: see [SOPS in Git](certificates.md#sops-in-git).

Traefik reads each dynamic file as a Go template. When a file contains `{{`,
the appliance cannot parse it, so it only scans that file for reserved names.
That scan refuses the text `appliance-revision` and each key named
`appliance`, in any section, for example a service named `appliance`. An
error in a template file shows up only when Traefik does not load the commit.

## What happens to a commit

git-sync fetches the repository once per `config.git.period`. The appliance
then takes the newest commit of the ref; commits pushed in between are never
checked. For a new commit, it copies the configuration into a snapshot,
decrypts the SOPS files, runs the checks, merges the static file with its own
values (below), and compares the result with the static file that Traefik
runs.

A dynamic change, where the static file is the same: the appliance makes the
snapshot live and sends SIGHUP to Traefik. Traefik reloads without a restart,
and open requests finish. Traefik builds its middlewares and health checks
again on a reload, so the counters of `inFlightReq`, and of `rateLimit`
without Redis, start from zero. If the local probe does not show the new revision within 15 seconds, the
appliance switches back and refuses the commit.

A static change: the VM keeps serving its revision and reports the commit in
`X-Appliance-Config-Pending`. A reboot does not apply it; a new VM does. Every
later commit waits too, until the static file is the same as the live one
again, and that includes dynamic-only commits such as a certificate rotation.
The comparison runs on the decoded files, so a comment or a new key order is
not a change. With OpenTofu, change `config_generation` to replace the VMs:
see [Rollout](nutanix.md#rollout).

A refused commit: it failed a check, or Traefik did not load it in time. The
VM keeps the last good revision and reports the commit in
`X-Appliance-Config-Refused`. The reason is in the journal and in
`state.json`: see [Troubleshooting](operations.md#troubleshooting).

On a new VM, the appliance starts Traefik with the first commit and gives it
60 seconds to load it. Without a good revision, Traefik stays stopped and the
gate stays closed, and the VM tries the newest commit again at each run of the
apply step.

### Retries, new VMs and timing

- A VM that serves a revision never retries a refused commit. To try again,
  push a new commit, even an empty one (`git commit --allow-empty`).
- A VM with no good revision tries the newest commit again at each run of the
  apply step, about once a minute. Each try that fails writes a `refused`
  line again. A commit that Traefik did not load in time can therefore go
  live on a later try.
- `X-Appliance-Config-Refused` keeps the last refused commit after later good
  commits and after a reboot. A monitor should alert when the value changes,
  not when it is present.
- A new VM applies the newest commit, pending or not. A change of
  `vm_count` starts a new generation, which replaces all VMs of the set.
- Each VM decides alone. A commit reaches the VMs of a set within about one
  `config.git.period`, and a busy VM can refuse a commit that the others took,
  because it missed the 15-second limit.

To limit the effect of a wrong commit, give each set its own ref or path, and
let a canary set follow the branch first. A canary set is a separate set, with
its own load balancer address.

### What the checks catch

The appliance refuses a commit with:

- a file that does not parse as YAML or TOML, or a static file that is not a
  mapping;
- a static key that is not [allowed](#allowed-static-keys), a key that is not
  ASCII text, or two static keys that differ only in letter case;
- a [reserved name](#reserved-names) or a symbolic link that leaves the
  configuration;
- a SOPS file that does not decrypt;
- a configuration that Traefik does not load within 15 seconds. The tests
  show that an unknown key in a dynamic file can end up refused or live, so
  do not count on this check for it.

These go live, because Traefik loads the rest of the configuration:

- a router that points to a missing service or middleware, or a rule with an
  error. Traefik logs an error and skips that router;
- a missing or wrong certificate. Traefik serves its default certificate;
- a backend that is down;
- a new version of a file that the static file names by path, such as a CA for
  `serversTransport.rootCAs`. Traefik reads that file only when it starts, but
  the appliance compares only the static file, so the VM reports the new
  revision while Traefik keeps the old content until its next start, for
  example a reboot. To change such a file, give the new file a new name, and
  put that name in the static file. This is a static change, so the new file
  goes live only with a new VM.

## Response headers

Add the middleware `appliance@file` to a router or an entry point. It adds
these response headers:

| Header | Value |
| --- | --- |
| `X-Appliance-Node` | The host name of the VM. |
| `X-Appliance-Version` | The appliance version. |
| `X-Appliance-Config-Revision` | The full hash of the commit that Traefik serves. |
| `X-Appliance-Config-Pending` | A commit that waits for a new VM, if any. |
| `X-Appliance-Config-Refused` | The last refused commit, if any. It stays after later good commits. |

Behind a load balancer, each connection reaches one VM. Ask each VM directly:

```sh
curl -skI --resolve app.example.org:443:<VM address> https://app.example.org/ \
  | grep -i '^x-appliance'
```

The headers give every client the host name, the version and the commit
hashes. If that matters, put the middleware on an internal router only. On the
VM, the local probe returns the same headers:
`curl -si http://127.0.0.1:9180/appliance/revision`.

## The readiness gate

The firewall of the VM accepts loopback traffic, packets of open connections,
SSH on TCP port 22 from any source, DHCP replies and ICMP. Every other new
connection goes through the gate: while the gate is closed, a TCP connection
gets a reset and other packets are dropped. An open gate accepts everything,
on every port.

The `appliance-gate` service asks the local probe for the revision every
second, with a 1-second timeout. The gate opens after 3 good answers in a row
and closes after 3 failed ones. It starts closed at boot, and it closes when
the service stops.

A load balancer with a TCP health check sees a VM as healthy only while
Traefik runs a revision. The probe goes through the appliance router on
loopback; it does not test your routers or your backends. When the gate
closes, Flow notices after the `interval` × `unhealthy_threshold` of the
session health check (15 seconds by default), and new connections to that VM
get resets until then.

The appliance does not stop a dynamic router from using the entry point
`appliance`. Such a router can answer the probe in place of the appliance
router and open the gate, so keep your routers off that entry point.

An open gate exposes every port that Traefik listens on. A router to
`api@internal` on a public entry point exposes the API with no authentication.
`metrics.prometheus` without an `entryPoint` makes Traefik open its `traefik`
entry point on port 8080.

## What the appliance adds to the static file

The appliance merges your static file with its own values. It replaces each of
these, whatever the letter case of the key:

- the entry point `appliance` on `127.0.0.1:9180`, with `ping` on it and
  `manualRouting: true`. To answer health checks on an entry point of your
  own, add a router to the service `ping@internal`;
- the file provider: the directory `/etc/traefik/dynamic`, with `watch: false`;
- `transport.lifeCycle.graceTimeOut` on each of your entry points, from
  `traefik.shutdown_timeout`;
- `hub.tokenFilePath`, when a Hub token is set. It removes `hub.token`;
- with `otlp`: OTLP export for `metrics`, `log` and `accessLog`, and
  `experimental.otlpLogs`. This turns the access log on, and Traefik still
  writes each access log line to the journal as well.

If no entry point sets `asDefault`, the appliance sets `asDefault: true` on
each entry point that is not UDP. Since the `appliance` entry point always
exists, Traefik never creates its default entry point on port 80, so declare
each entry point that you need.

## Allowed static keys

Traefik reads static keys case-insensitively, and the appliance compares them
in lower case. The static file can use these top-level keys:

| Key | Rule |
| --- | --- |
| `global`, `serversTransport`, `tcpServersTransport`, `metrics`, `tracing`, `hostResolver`, `core` | Allowed. |
| `entryPoints` | Allowed. The name `appliance` is reserved. |
| `providers` | Only `providersThrottleDuration` and `file`. The appliance replaces `file`. |
| `api` | Allowed, except `api.insecure`. |
| `ping` | Allowed. The appliance replaces it. |
| `log`, `accessLog` | Allowed, except `filePath`. Traefik writes to the journal. |
| `hub` | Only with a Hub token, and only `token` and `tokenFilePath`. The appliance replaces both. |
| `experimental` | Only `otlpLogs`. |

The appliance refuses every other key, for example `certificatesResolvers`,
`ocsp`, `spiffe`, `experimental.plugins`, `experimental.localPlugins`, the
providers other than `file`, and the other `hub` keys. Those keys load
configuration or plugins from the network at run time, or keep state that the
appliance does not manage.

The allowed keys still reach the network. Metrics, tracing and OTLP exporters
send data where the static file says. Push access to the repository therefore
controls the routing and the telemetry of each VM that follows it.

### Who to trust with a Hub token

In the Traefik Hub edition, trust each person who can push to the
configuration repository with the Hub token. The checks of the appliance do
not keep the token from these persons. Give push access only to persons who
can have the Hub token.

The `traefik` service can run only the Traefik Proxy, Traefik Hub and git-sync
binaries of the image. Traefik cannot start other programs on the VM.

Keep `providersThrottleDuration` well below 15 seconds. Traefik waits that
long between two reloads, and the appliance refuses a commit that does not
load within 15 seconds.

The value of each top-level key must be a mapping. The appliance refuses a key
that is not ASCII text in the static file and in the dynamic files, for
example a key with the tag `!!binary`. The refusal reason names the key.

## Reserved names

The appliance refuses a commit that uses one of these names:

- the directory `dynamic/!appliance/`, and each name in `dynamic/` that sorts
  before it in byte order, such as a name that starts with a space or the name
  `!a.yaml`. Traefik reads the dynamic files in byte order and keeps the first
  definition of a name, so the file of the appliance in `dynamic/!appliance/`
  has to come first;
- the top-level names `secrets` and `traefik.yaml`;
- the middleware `appliance`, the router `appliance-revision` and the static
  entry point `appliance`;
- a symbolic link that points out of the configuration directory, to a path
  that does not exist, or to a reserved path.
