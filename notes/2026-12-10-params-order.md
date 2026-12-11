# The order of the parameters step and cloud-init

Date: 2026-12-10.

## Task

The design puts `appliance-params` after `cloud-init-local.service` and before
`systemd-networkd.service`. The step reads the user-data from
`/var/lib/cloud/instance/user-data.txt`, and it writes the network file before
networkd starts.

## What did not work

The `boot` VM test showed `appliance: invalid parameters: user-data: is missing`
on the first boot. cloud-init 26.2 finds the config drive in the local stage, but
it writes `user-data.txt` only in the network stage (`cloud-init.service`). The
nixpkgs unit orders `cloud-init.service` after `network-online.target`, so the
network stage always runs after networkd.

## What the appliance does

The parameters step runs two times:

1. `appliance-params-stored.service` runs `appliance-params --stored-only` after
   `cloud-init-local.service` and before networkd. It renders the stored copy
   `params.json`, if there is one. On a first boot, there is no copy, and the
   step does nothing.
2. `appliance-params.service` runs after `cloud-init.service`. On a first boot,
   it reads the user-data, validates it, stores it, renders the files, and
   reloads networkd. On a later boot, it renders the stored copy again.

The result:

- On a later boot, a static address is in effect before networkd starts.
- On a first boot, the VM starts with the fallback DHCP configuration. Then the
  parameters step changes the network to the configured static address. A site
  without DHCP waits for `systemd-networkd-wait-online` before cloud-init runs
  its network stage. This delay occurs on the first boot only.

## Other options

- Order `cloud-init.service` before networkd. The datasources in the MVP
  (ConfigDrive, NoCloud) are local, so this can work. It changes the nixpkgs
  units of cloud-init, and a later network datasource needs the network first.
- Read the config drive in the parameters step. The design rejected a second
  reader of the config drive.

## If the problem occurs again

Look for `Writing to /var/lib/cloud/instances/<id>/user-data.txt` in the
cloud-init log, and compare its time with the start of `appliance-params`.
