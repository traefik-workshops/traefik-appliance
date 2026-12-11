# Deploy the appliance on Nutanix AHV

Two OpenTofu modules deploy a set of appliance VMs behind a Flow network load
balancer session:

- [`nutanix-flow-lb`](https://github.com/traefik-workshops/traefik-appliance/blob/main/terraform/modules/nutanix-flow-lb/README.md) creates
  the category of the set and the session: the virtual IP address (VIP), the
  ports, and the health check.
- [`nutanix-appliance`](https://github.com/traefik-workshops/traefik-appliance/blob/main/terraform/modules/nutanix-appliance/README.md)
  uploads the image, creates the VMs with the category, and replaces them in a
  rollout.

The session sends traffic to each VM that has the category and passes the
health check. The example in
[`terraform/examples/nutanix`](https://github.com/traefik-workshops/traefik-appliance/tree/main/terraform/examples/nutanix) calls both
modules. [Examples](examples/README.md#opentofu) has short snippets that use
the modules from a release tag.

## What you need

On Nutanix:

- Prism Central with Flow Virtual Networking and the v4 APIs.
- A VPC, and an overlay subnet in the VPC with IP address management (IPAM).
  The VMs get their addresses from it.
- A subnet for the VIP.
- An AHV cluster. A project is optional. A VM in a project can use only the
  subnets and the images of the project.
- A Prism Central user that can manage images, VMs, categories, VM
  anti-affinity policies and load balancer sessions, and read subnets and tasks.

On the runner, the machine that runs `tofu apply`:

- OpenTofu 1.9 or later.
- bash, curl and jq. The modules run scripts that call Prism Central.
- A network path to Prism Central on port 9440. The runner needs no path to
  the VMs.

From the release of the appliance: the URL of the qcow2 file, and its SHA-256
checksum from `SHA256SUMS`. Copy the checksum from a release that you trust.

## Credentials

The provider and the scripts read these environment variables:

| Variable | Default | Value |
| --- | --- | --- |
| `NUTANIX_ENDPOINT` | none | The address of Prism Central. |
| `NUTANIX_PORT` | `9440` | The port of Prism Central. |
| `NUTANIX_USERNAME` | none | The user. |
| `NUTANIX_PASSWORD` | none | The password. |
| `NUTANIX_INSECURE` | `false` | `true` accepts a certificate that the runner cannot verify. |

The scripts send the user and the password. They do not use an API key.
curl reads the credentials from a file descriptor, so they are not on its
command line.

The OpenTofu state holds `cloud_config`, with all its secrets. Keep the state
encrypted, or in a backend with access control.

## Deploy

1. Copy the example files and replace each `<...>` value:

   ```sh
   cd terraform/examples/nutanix
   cp terraform.tfvars.example terraform.tfvars
   cp cloud-config.example.yaml cloud-config.yaml
   ```

2. Declare all entry point ports in `ports` now. See
   [Ports](#ports-declare-all-of-them-at-the-start).
3. Set the credentials:

   ```sh
   export NUTANIX_ENDPOINT=<Prism Central address>
   export NUTANIX_USERNAME=<user> NUTANIX_PASSWORD=<password>
   ```

4. Deploy:

   ```sh
   tofu init
   tofu plan
   tofu apply
   ```

5. Send traffic to the VIP (output `vip`).

Do not commit `terraform.tfvars` or `cloud-config.yaml`. The second file holds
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

The `ref` selects the version of the module code. The input `image` selects
the VM image. The input `appliance_version` is the name of that version: the
module puts it in the image name and in the generation. Nothing checks that the
two inputs agree, so change them together.

[Examples](examples/README.md#opentofu) has three snippets: a set of 2 VMs, a
rollout to a new version, and a set that runs Traefik Hub.

## Ports: declare all of them at the start

Declare all entry point ports of Traefik when you create the session.

A change of the ports or of the health check deletes the session and creates it
again. The VIP is down during the change. Nobody has tested a change in place
yet.

One session with several ports is not tested on Flow yet. If Flow does not send
a connection on port A to port A of a member, use one session for each port.

## One category and one name for each set

Give each set its own category. Do not give the category of a set to another
VM. The health wait and the drain stop when a member of the session is not a VM
of the set.

Give each set a name that no other set in Prism Central uses. The drain finds
the old VMs of a set by their names, `<name>-<generation>-<number>`, in all of
Prism Central. Two OpenTofu states with the same set name drain the VMs of each
other. The generation has 8 hexadecimal characters, so a set `edge` does not
take the VMs of a set `edge-dr`.

A VM with a name of the set that is not in the OpenTofu state is an old VM
too, for example after an apply that was stopped by force. The drain sends an
ACPI shutdown to it, but OpenTofu does not delete it. Delete such a VM in Prism
Central.

## Do not use `-target` on the VMs

Do not use `-target` on the VMs of the module. A targeted apply skips the
health wait and the drain, and deletes the old VMs while they serve traffic.

## Rollout

A new generation replaces all VMs. These inputs make a new generation: the
version, the image, `cloud_config`, `config_generation`, the cluster, the
project, the subnet, the category and the VM size. The VMs read `cloud_config`
at the first boot only, so a change of the document needs new VMs. Change
`config_generation` to replace the VMs with the same inputs.
[`examples/terraform/rollout`](examples/terraform/rollout/main.tf) keeps the
version in `terraform.tfvars`, so a rollout is a change of two values.

An apply with a new generation does these steps:

1. It uploads the image, or uses an image with the same name, checksum and
   project.
2. It creates the new VMs, with the category.
3. It waits until each session that selects the category lists each new VM as
   HEALTHY on each port. It waits for 900 seconds at most, and reads the
   sessions each 10 seconds.
4. It drains the old VMs:
   1. It stops when fewer than `vm_count` new VMs are HEALTHY. It does this
      check also when no old VM is left.
   2. It stops when a member of these sessions is not a VM of this set: its
      name does not match `<name>-<generation>-<number>`.
   3. It finds the old VMs: the members of these sessions, and the VMs with a
      name of the set, that are not VMs of the set now.
   4. It removes the category from each old VM that has it.
   5. It waits until no session lists an old VM, for 300 seconds at most.
   6. It waits `drain_delay` seconds (default 25), one time for all old VMs.
   7. It sends an ACPI shutdown to each old VM. It waits for the power state
      OFF for `shutdown_timeout` of `cloud_config` + 60 seconds at most.
5. It deletes the old VMs.

An old VM that no session lists still gets steps 6 and 7. This occurs after a
change of the category or of the VPC, and after a drain that stopped.

The messages of steps 3 and 4 start with `lb-wait:` and `drain:`.

A second apply with the same inputs changes nothing.

Give `drain_delay` a value larger than `interval` × `unhealthy_threshold` of the
health check of the session. The default values are 25 and 5 × 3 = 15.

### Change of the number of VMs

- A larger `vm_count` adds VMs. The apply waits until they are HEALTHY. It drains
  nothing.
- A smaller `vm_count` drains the VMs with the highest numbers and deletes them.
- `tofu destroy` deletes all VMs and the session. It does not drain the VMs.

## Recovery after a failed rollout

A failed step 3 or 4 stops the apply before step 5. The old VMs stay in the
state, and OpenTofu shows them as deposed objects. They keep serving traffic,
except the old VMs that the drain removed from the session.

### The new VMs are not HEALTHY (step 3)

| Message | Cause |
| --- | --- |
| `lb-wait: not HEALTHY after 900s: [...]` | The NICs in the list did not pass the health check. |
| `lb-wait: no load balancer session in VPC <id> selects category <id>` | The session is not there, or it is in another VPC. |
| `lb-wait: foreign target: VM <id> (<name>) has the category of the set` | A VM that is not a VM of the set has the category. Remove the category from it. |

For a VM that is not HEALTHY:

1. Read the serial console of a new VM in Prism Central. The appliance writes
   errors in its parameters there.
2. Correct the input, or set the version and the image of the last good
   rollout again.
3. Run `tofu apply`.

The next apply creates new VMs for the corrected input. Then the drain removes
the old VMs and the VMs that failed. With the same input, the apply waits for
the same VMs again, for example after a network problem.

### The drain stops (step 4)

| Message | Cause | Action |
| --- | --- | --- |
| `drain: N VMs of the set are HEALTHY, M needed` | A new VM is not HEALTHY now. | Examine the new VMs, then apply again. |
| `drain: foreign member: VM <id> (<name>) has the category of the set` | A VM that is not a VM of the set has the category. | Remove the category from that VM, then apply again. The drain does not touch it. |
| `drain: POST <path>: 400 {...}` | Prism Central refused a request. For example, `VMM-30113` on the removal of a category that the VM does not have now. | Apply again. The drain reads each VM again before it changes it. |
| `drain: the list ... has more than 50 pages` | The answer of a list does not end. | Examine Prism Central, then apply again. |
| `drain: a session still lists [...] after 300s` | Flow did not remove the old VMs. | Examine the session in Prism Central, then apply again. |
| `drain: task <id> FAILED: [...]` | Prism Central refused a change of an old VM. | Read the error in the message, then apply again. |

The next apply runs the drain again. The drain skips an old VM that is gone. An
old VM that has no category now still gets the drain delay and the ACPI
shutdown.

## Open questions

These items are not measured on Flow yet. The values and the steps above can
change when they are.

- Several ports in one session: does Flow send a connection on port A to port
  A of a member?
- A change of the ports in place: is the VIP down during the change?
- After the removal of a category, do new connections stop, and do open
  connections continue? The answer gives the correct `drain_delay`.
- Do open connections move to another VM when members are added or removed?
- From which address and to which port does the health check go?
- The drain lists the VMs with `$filter=startswith(name,'<name>-')`. This
  filter is not tested against Prism Central yet. If Prism Central refuses it,
  the drain stops, and the old VMs stay.
- Each VM gets serial port 0 for the console messages. This is not tested on
  AHV yet.
