# Deploy on Nutanix AHV

Two OpenTofu modules put a set of appliance VMs behind a Flow network load
balancer session:

- [`nutanix-flow-lb`](https://github.com/traefik-workshops/traefik-appliance/blob/main/terraform/modules/nutanix-flow-lb/README.md)
  creates the category of the set and the session: the virtual IP address
  (VIP), the ports and the health check.
- [`nutanix-appliance`](https://github.com/traefik-workshops/traefik-appliance/blob/main/terraform/modules/nutanix-appliance/README.md)
  has Prism Central fetch the image, creates the VMs with the category, and
  replaces them in a rollout.

The session sends traffic to each VM that has the category and passes the
health check.
[`terraform/examples/nutanix`](https://github.com/traefik-workshops/traefik-appliance/tree/main/terraform/examples/nutanix)
calls both modules, and [Examples](examples/README.md#opentofu) has shorter
snippets that use the modules from a release tag.

## What you need

On Nutanix:

- Prism Central with Flow Virtual Networking. The modules call the v4 APIs
  (networking v4.4 for the load balancer sessions, vmm v4.0, prism v4.0)
  through the `nutanix/nutanix` provider 2.5 and their own scripts. No minimum
  version is tested yet.
- A VPC with an overlay subnet for the VMs. Its IP address management (IPAM)
  gives the addresses. A rollout needs free addresses for the old VMs and the
  new VMs: 2 × `vm_count`, or the old plus the new `vm_count` when the number
  changes.
- A static VIP in an overlay subnet of the same VPC.
- A route out of the VPC for what the VMs reach: the Git server, NTP, DNS, the
  OTLP endpoint, and the Hub platform with a Hub token.
- HTTPS access from Prism Central to the release URL: Prism Central downloads
  the image itself. Without it, upload the image yourself and give the module
  `image = { ext_id = "..." }`.
- An AHV cluster. A project is optional; with one, the VMs and the uploaded
  image belong to it.
- A Prism Central user that can manage images, VMs (create, delete, power
  actions, categories), categories, VM anti-affinity policies and load
  balancer sessions, and read subnets, VPCs and tasks. The drain also lists
  VMs across all of Prism Central.

On the runner, the machine that runs `tofu apply`:

- OpenTofu 1.9 or later;
- bash, curl and jq: the modules run scripts that call Prism Central;
- a route to Prism Central on port 9440. The runner needs no route to the
  VMs, but you need one, or a jump host, to reach them over SSH.

From the release: the URL of the qcow2 file and its SHA-256 from
`SHA256SUMS`. See [Updates](operations.md#updates) for what to check before
you use a release.

## Credentials

The provider and the scripts read these environment variables:

| Variable | Default | Value |
| --- | --- | --- |
| `NUTANIX_ENDPOINT` | none | The host name or address of Prism Central, without `https://`. |
| `NUTANIX_PORT` | `9440` | The port of Prism Central. |
| `NUTANIX_USERNAME` | none | The user. |
| `NUTANIX_PASSWORD` | none | The password. |
| `NUTANIX_INSECURE` | `false` | `true` accepts a certificate that the runner cannot verify. |

The scripts log in with the user and the password; they do not use an API
key. curl reads the credentials from a file descriptor, so they never appear
on its command line. The scripts read these variables and not the provider
block, so one root module talks to one Prism Central.

The OpenTofu state holds `cloud_config` with all its secrets. Keep the state
encrypted, or in a backend with access control.

## Deploy

1. Copy the example files:

    ```sh
    cd terraform/examples/nutanix
    cp terraform.tfvars.example terraform.tfvars
    cp cloud-config.example.yaml cloud-config.yaml
    ```

2. In `terraform.tfvars`, set `appliance_version` and `image.url` to the
    [published release](https://github.com/traefik-workshops/traefik-appliance/releases)
    that you want, and replace each `<...>` value.
3. In `cloud-config.yaml`, replace each `<...>` value. Leave out `hostname`:
    the module gives each VM its VM name as host name.
4. List every entry point port of your static file in `ports` now. See
    [Ports](#ports).
5. Set the credentials:

    ```sh
    export NUTANIX_ENDPOINT=<Prism Central host>
    export NUTANIX_USERNAME=<user> NUTANIX_PASSWORD=<password>
    ```

6. Deploy:

    ```sh
    tofu init
    tofu plan
    tofu apply
    ```

7. Send traffic to the VIP (output `vip`).

Do not commit `terraform.tfvars` or `cloud-config.yaml`; the second holds
secrets.

## Use the modules in your own code

Give each module a source with a release tag:

```hcl
module "lb" {
  source = "github.com/traefik-workshops/traefik-appliance//terraform/modules/nutanix-flow-lb?ref=v0.1.0-alpha.3"
  # ...
}

module "appliance" {
  source = "github.com/traefik-workshops/traefik-appliance//terraform/modules/nutanix-appliance?ref=v0.1.0-alpha.3"
  # ...
}
```

The `ref` picks the module code. The input `image` picks the VM image, and
`appliance_version` is the name of that version: it goes into the image name
and into the generation. Nothing checks that the two agree, so change them
together, and keep one spelling: `v0.1.0` and `0.1.0` are both accepted but
give different names, so a change of spelling is a rollout. `latest` (with
`allow_latest = true`) is only a label; it does not fetch anything.

[Examples](examples/README.md#opentofu) has three snippets: a set of 2 VMs, a
rollout to a new version, and a set that runs Traefik Hub.

## Sets, names and categories

A set is the VMs of one `nutanix-appliance` call. Its name has 2 to 31
lower-case letters, digits and dashes, and starts with a letter. It appears in
several places:

- the VM names, `<name>-<generation>-<number>`;
- the session name, and the category `TraefikAppliance=<name>`, from
  `nutanix-flow-lb`;
- the name of the VM anti-affinity policy. The policy is on by default and
  spreads the VMs over the hosts when it can.

Give each set a name that no other set in Prism Central uses. The drain finds
the old VMs of a set by name across all of Prism Central, so two OpenTofu
states with the same set name drain each other's VMs. The session script also
finds its session by name. If a session with that name exists and does not
select the category of the set, the create step stops with exit code 1 and
changes nothing. The generation has 8 hexadecimal characters, so a set `edge`
does not take the VMs of a set `edge-dr`.

Give each set its own category, and do not put that category on any other VM:
the health wait and the drain stop when a member of the session is not a VM of
the set.

A VM with a set name that is not in the OpenTofu state counts as an old VM, for
example after an apply that was killed. The drain sends it an ACPI shutdown,
but OpenTofu does not delete it: delete it in Prism Central.

## Ports

List every entry point port of Traefik when you create the session. A change
of the ports, the health check, the VIP, the VPC or the name replaces the
session: the module deletes it and creates it again, and the VIP is down in
between.

All ports of a session use one protocol, TCP or UDP. One session with several
ports is not tested on Flow yet. If Flow does not send a connection on port A
to port A of a member, you need one session for each port. `nutanix-appliance`
takes one category and each `nutanix-flow-lb` call makes its own, so create
the extra sessions yourself, selecting the category of the set.

The health check uses the protocol of the listener: a TCP connect to each
port, every 5 seconds by default, with a 2-second timeout and 3 checks to
change state. The [readiness gate](configuration.md#the-readiness-gate) of
the VM resets those connections until Traefik serves a revision.

## Rollout

A new generation replaces all VMs. A change of any of these inputs starts one:
the version, the image, `cloud_config`, `config_generation`, the cluster, the
project, the subnet, the category, the VM size and `vm_count`. The VMs read
`cloud_config` at first boot only, so a change of the document needs new VMs.
Change `config_generation` to replace the VMs with the same inputs, for
example to apply a static change from Git. For a version change, see the
[rollout example](examples/README.md#opentofu).

Do not run `tofu apply -target` on the VMs. A targeted apply skips the health
wait and the drain, and deletes the old VMs while they still serve traffic.

An apply with a new generation runs these steps:

1. If an image with the same name and checksum exists, and another set or a
    person uploaded it, the module uses it. With `project_ext_id`, the image
    must also be in that project. Otherwise the module creates one: Prism
    Central downloads the URL, and the module gives it the SHA-256 to check. The module
    deletes its own upload when the version changes, so going back to an older
    version downloads it again.
2. It creates the new VMs, with the category.
3. It waits until each session that selects the category lists each new VM as
    HEALTHY on each port. It reads the sessions every 10 seconds, for 900
    seconds at most.
4. It drains the old VMs:
    1. It stops if fewer than `vm_count` VMs of the set are HEALTHY. It checks
        this even when no old VM is left.
    2. It stops if a member of these sessions is not a VM of the set: its name
        does not match `<name>-<generation>-<number>`.
    3. It finds the old VMs: each session member that is not a current VM,
        and each VM whose name matches the set but is not a current VM.
    4. It removes the category from each old VM that has it.
    5. It waits until no session lists an old VM, for 300 seconds at most.
    6. It waits `drain_delay` seconds (default 25), once for all old VMs.
    7. It sends an ACPI shutdown to each old VM and waits for the power state
        OFF, for `traefik.shutdown_timeout` plus 60 seconds at most.
5. It deletes the old VMs, also those that are still on.

An old VM that no session lists still gets the drain delay and the ACPI
shutdown: after a change of the category or of the VPC, and after a drain that
stopped.

The messages of steps 3 and 4 start with `lb-wait:` and `drain:`. A second
apply with the same inputs changes nothing.

With the defaults, the waits alone can add up to about 22 minutes for one set.
Set your pipeline timeouts above that.

Give `drain_delay` a value larger than the `interval` × `unhealthy_threshold`
of the session health check. The defaults are 25 and 5 × 3 = 15. This covers
the worst case, which nobody has measured yet: that Flow sends new connections
to an old VM until its health check fails.

### Change the number of VMs

A change of `vm_count` is an ordinary rollout: the apply creates a new
generation with the new number of VMs, then drains and deletes all old VMs.
The subnet needs free addresses for the old VMs and the new VMs. Each new VM
applies the newest commit of the ref.

`tofu destroy` deletes the VMs, the session, the category, the anti-affinity
policy and the image that the set uploaded. It does not drain the VMs.

### Roll back a version

Set the version and the image of the last good rollout again, and apply. It is
an ordinary rollout. The new VMs take the newest commit of the ref: if that
commit depends on the newer version, revert it in Git too.

## Recovery after a failed rollout

A failed step 3 or 4 stops the apply before step 5. The old VMs stay in the
state, and OpenTofu shows them as deposed objects. They keep serving traffic,
except the old VMs whose category the drain already removed.

### The new VMs are not HEALTHY (step 3)

| Message | Cause |
| --- | --- |
| `lb-wait: not HEALTHY after 900s: [...]` | The NICs in the list did not pass the health check. |
| `lb-wait: no load balancer session in VPC <id> selects category <id>` | The session does not exist, or it is in another VPC. |
| `lb-wait: foreign target: VM <id> (<name>) has the category of the set` | A VM outside the set has the category. Remove the category from it. |

For a VM that is not HEALTHY:

1. Find the cause on a new VM: see
    [Troubleshooting](operations.md#troubleshooting).
2. Fix the input, or set the version and the image of the last good rollout
    again.
3. Run `tofu apply`.

The next apply creates new VMs for the corrected input, and the drain removes
the old VMs and the failed ones. With the same input, the apply waits for the
same VMs again, which helps after a network problem.

### The drain stops (step 4)

| Message | Cause | Action |
| --- | --- | --- |
| `drain: N VMs of the set are HEALTHY, M needed` | A VM of the set is not HEALTHY now. | Examine the new VMs, then apply again. |
| `drain: foreign member: VM <id> (<name>) has the category of the set` | A VM outside the set has the category. | Remove the category from that VM, then apply again. The drain leaves it alone. |
| `drain: POST <path>: 400 {...}` | Prism Central refused a request, for example `VMM-30113` when the category to remove is already gone. | Apply again. The drain reads each VM again before it changes it. |
| `drain: the list ... has more than 50 pages` | A list answer does not end. | Examine Prism Central, then apply again. |
| `drain: a session still lists [...] after 300s` | Flow did not remove the old VMs. | Examine the session in Prism Central, then apply again. |
| `drain: task <id> FAILED: [...]` | Prism Central refused a change to an old VM. | Read the error in the message, then apply again. |

The next apply runs the drain again. It skips an old VM that is gone. An old
VM that has lost its category still gets the drain delay and the ACPI
shutdown.

## Open questions

Nobody has measured these on Flow yet. The values and the steps above can
change once someone does.

- Several ports in one session: does Flow send a connection on port A to port
  A of a member?
- After the removal of a category, do new connections stop while open ones
  continue? The answer sets the right `drain_delay`.
- Do open connections move to another VM when members join or leave?
- From which address, and to which port, does the health check come? Which
  Flow security policies must allow it?
- Which Prism Central, AOS and Flow Virtual Networking versions, and which
  license tier, serve the v4.4 load balancer session API?
- Can the VIP sit in an external subnet?
- The drain lists the VMs with `$filter=startswith(name,'<name>-')`, which is
  not tested against Prism Central yet. If Prism Central refuses it, the drain
  stops and the old VMs stay.
- Each VM gets serial port 0 for the console messages; this is not tested on
  AHV yet.
- Does Prism Central refuse a downloaded image whose SHA-256 is not the one
  that the module gives? No test shows it yet. Check the download yourself:
  see [Updates](operations.md#updates).
