# nutanix-appliance

A set of Traefik appliance VMs on Nutanix AHV, behind a Flow network load
balancer session that selects their category. The module uploads or reuses the
image, creates the VMs, waits until the session reports each new VM as
HEALTHY, drains the old VMs, and then deletes them.

The session and the category come from the module
[nutanix-flow-lb](../nutanix-flow-lb/README.md), or from your own objects. The
module finds each session that selects the category in the VPC of the subnet.

## Usage

```hcl
module "appliance" {
  source = "../../modules/nutanix-appliance"

  name              = "edge"
  appliance_version = "v0.1.0-alpha.4"
  image = {
    url    = "https://github.com/traefik-workshops/traefik-appliance/releases/download/v0.1.0-alpha.4/traefik-appliance-0.1.0-alpha.4-x86_64.qcow2"
    sha256 = "<sha256 from SHA256SUMS of the release>"
  }
  cluster_ext_id  = "<cluster>"
  project_ext_id  = "<project>"
  subnet_ext_id   = "<overlay subnet in the VPC of the session>"
  category_ext_id = module.lb.category_ext_id
  cloud_config    = file("cloud-config.yaml")
}
```

The provider and the scripts read `NUTANIX_ENDPOINT`, `NUTANIX_PORT`,
`NUTANIX_USERNAME`, `NUTANIX_PASSWORD` and `NUTANIX_INSECURE`. The runner needs
bash, curl and jq. The runner needs no path to the VMs.

## Generations

A generation is a hash of the version, the image checksum (or the image extId),
`cloud_config`, `config_generation`, the cluster, the project, the subnet, the
category, the VM size and `vm_count`. The VM names carry it:
`<name>-<generation>-<number>`. A new generation replaces all VMs, new VMs
first. A change of `vm_count` is a new generation too, so it replaces all VMs.

The VMs read `cloud_config` at the first boot only. Without a `hostname` key,
the module adds `hostname: <VM name>` to the user-data of each VM. AHV refuses a
user-data longer than 32000 characters in base64, and a precondition refuses it
at plan time.

## Rollout and drain

For a new generation, an apply:

1. uploads or reuses the image;
2. creates the new VMs, with the category;
3. waits until each session that selects the category lists each new VM as
   HEALTHY on each port (900 s at most);
4. drains the old VMs (`scripts/drain.sh`):
   1. stops when fewer than `vm_count` VMs of the set are HEALTHY, also when no
      old VM is left;
   2. stops when a member of these sessions is not a VM of the set: its name
      does not match `<name>-<generation>-<number>`;
   3. finds the old VMs: the members of these sessions and the VMs with a name
      of the set, that are not VMs of the set now;
   4. removes the category from each old VM that has it;
   5. waits until no session lists an old VM (300 s at most);
   6. waits `drain_delay` seconds, one time;
   7. sends an ACPI shutdown to each old VM, and waits for the power state OFF
      for up to `shutdown_timeout` of `cloud_config` + 60 s;
5. deletes the old VMs.

A failure in step 3 or 4 stops the apply before step 5. The old VMs keep
serving, except those whose category the drain already removed in step 4.4.
Fix the input, or go back to the old version, and apply again: the apply runs
the failed step again.

`tofu destroy` deletes the whole set and does not drain it.

Give each set its own category, and a name that no other set in Prism Central
uses: the drain finds the old VMs by their names.

Do not use `-target` on the VMs. A targeted apply skips the health wait and the
drain.

## Image

- `{ ext_id }`: the VMs use this image.
- `{ url, sha256 }`: the module looks for an image named
  `traefik-appliance-<version>` with the same checksum and project, and uses it.
  Else Prism Central downloads the URL and puts the image in the project. The
  module gives Prism Central the checksum, but no test shows yet that Prism
  Central refuses a file with another checksum. The project must be set at
  creation: a later update does not change it.

## Inputs

| Name | Type | Default | Description |
| --- | --- | --- | --- |
| `name` | string | required | The prefix of the VM names. |
| `appliance_version` | string | required | A release tag. `latest` needs `allow_latest`. |
| `allow_latest` | bool | `false` | Allows `latest`. A check shows a warning at each plan. |
| `image` | object | required | `{ url, sha256 }` or `{ ext_id }`. |
| `vm_count` | number | `2` | The number of VMs. |
| `cluster_ext_id` | string | required | The AHV cluster. |
| `project_ext_id` | string | `null` | The project of the VMs and of the image. |
| `subnet_ext_id` | string | required | The overlay subnet; its IPAM gives the addresses. |
| `category_ext_id` | string | required | The category that the session selects. |
| `vm` | object | `{}` | `{ vcpus = 2, memory_mib = 2048, disk_size_gib = 20 }`. |
| `cloud_config` | string, sensitive | required | The whole `#cloud-config` document. |
| `config_generation` | string | `""` | Change it to replace the set with the same version. |
| `anti_affinity` | bool | `true` | Spreads the VMs over the hosts. |
| `drain_delay` | number | `25` | Seconds between the moment no session lists the old VMs and their shutdown. |

## Outputs

| Name | Description |
| --- | --- |
| `appliance_version` | The version of the set. |
| `image_ext_id` | The image of the VMs. |
| `generation` | The generation of the set. |
| `vms` | For each VM: `name`, `ext_id`, `nic_ext_id`, `address`. |

## Tests

```sh
tofu -chdir=terraform/modules/nutanix-appliance init
tofu -chdir=terraform/modules/nutanix-appliance test
bash terraform/modules/nutanix-appliance/tests/lb-wait_test.sh
bash terraform/modules/nutanix-appliance/tests/drain_test.sh
```
