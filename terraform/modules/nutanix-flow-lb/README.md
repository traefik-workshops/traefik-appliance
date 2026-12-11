# nutanix-flow-lb

The category and the Flow network load balancer session of a set of appliances.
You create them one time. You can also create the same objects in a different
way and give the category to the module `nutanix-appliance`.

The category is `TraefikAppliance=<name>`. It has no project and is not shared.
The session selects the VMs that have the category.

The nutanix provider has no resource for a load balancer session. The script
`scripts/lb-session.sh` calls the networking API with the `NUTANIX_*` variables
of the runner. It creates the session, and adopts a session with the same name
and spec. It deletes and creates again a session with the same name and a
different spec only if that session selects the category of the set. Else it
stops with exit code 1 and changes nothing. At destroy, it deletes the session
only if its spec is still its own.

The script uses `scripts/pc-api.sh` of the module
[nutanix-appliance](../nutanix-appliance/README.md). Keep the two modules in
the same repository tree, as in this repository: a Git source with
`//terraform/modules/nutanix-flow-lb` downloads both.

Declare all entry point ports of Traefik when you create the session. A change
of the virtual IP address (VIP), the ports or the health check replaces the
session, and the VIP is down during the change.

All ports of a session use one protocol (TCP or UDP). One session with more than
one port is not tested yet on Flow.

## Usage

```hcl
module "lb" {
  source     = "../../modules/nutanix-flow-lb"
  name       = "edge"
  vpc_ext_id = "<VPC of the appliance subnet>"
  vip        = { subnet_ext_id = "<overlay subnet>", address = "10.0.0.20" }
  ports      = [{ port = 443 }]
}

# category_ext_id = module.lb.category_ext_id in nutanix-appliance
```

The runner needs bash, curl and jq, and the variables `NUTANIX_ENDPOINT`,
`NUTANIX_PORT`, `NUTANIX_USERNAME`, `NUTANIX_PASSWORD` and `NUTANIX_INSECURE`.

## Inputs

| Name | Type | Default | Description |
| --- | --- | --- | --- |
| `name` | string | required | The name of the session and the value of the category. |
| `vpc_ext_id` | string | required | The VPC of the session: the VPC of the appliance subnet. |
| `vip` | object | required | `{ subnet_ext_id, address }`: the static VIP and its overlay subnet. |
| `ports` | list | required | `[{ protocol = "TCP", port = 443 }]`: the entry point ports. One protocol for all. |
| `health` | object | `{}` | `{ interval = 5, timeout = 2, healthy_threshold = 3, unhealthy_threshold = 3 }`. |

## Outputs

| Name | Description |
| --- | --- |
| `category_ext_id` | The category, for `nutanix-appliance`. |
| `category` | `{ key, value }` of the category. |
| `session_name` | The name of the session. |
| `vip` | The VIP. |
| `health` | The health check. Give `drain_delay` of nutanix-appliance a larger value than `interval × unhealthy_threshold`. |

## Tests

```sh
tofu -chdir=terraform/modules/nutanix-flow-lb init
tofu -chdir=terraform/modules/nutanix-flow-lb test
bash terraform/modules/nutanix-flow-lb/tests/lb-session_test.sh
```
