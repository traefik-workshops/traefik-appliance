# 2026-12-10: the module nutanix-appliance

## Task

Port the VMs, the image and the health wait of the earlier lab code into a module
that deploys a set of appliances with the inputs of section 9.1 of the design.

## Decisions and changes from the design and the plan

- **`vm_count`, not `count`.** OpenTofu reserves the variable name `count`
  ("The variable name count is reserved"). The input is `vm_count`.
- **No input `session_ext_id`.** The plan adds it, but the session module cannot
  give it (see `2026-12-10-nutanix-flow-lb.md`). The scripts find each session in
  the VPC of the subnet that selects the category, as the lab code does. This
  works after a replacement of the session and with several sessions. A data
  source reads the VPC of the subnet; a postcondition refuses a subnet that is
  not in a VPC.
- **The health wait does not check the port.** The lab script refused a session
  whose listener did not serve its own port. This module does not know the
  ports. A NIC is ready when it is HEALTHY in each category target of each
  session that selects the category, so a session with two ports needs the NIC
  HEALTHY on both.
- **A host name for each VM.** The VMs share one `cloud_config`, so they would
  share its `hostname`, and `X-Appliance-Node` would not tell them apart. Without
  a `hostname` key, the module adds the line `hostname: <VM name>` at the end of
  the document. It adds the line only when the key is not there, so YAML never
  sees a duplicate key. With a `hostname` key, the VM gets the document as it is.
- **Image reuse.** The lookup reads the images named `traefik-appliance-<version>`
  and keeps those with the same checksum and the same project. It must not keep
  an upload of this set: else the next plan sees the upload as a reuse and
  deletes it. The description of an upload names the set, and the lookup skips
  that description. If the list API gives no checksum, the module uploads, which
  is safe.
- **The generation hashes the checksum of the image**, not its URL and not the
  extId of an upload. A mirror of the same file, or a new upload of the same file,
  does not replace the set.
- **`latest`.** Task B5 is not done (amendment 1). The module accepts `latest`
  only with `allow_latest = true`, and a `check` shows a warning at each plan.
  The operator still gives `image`; `latest` is only a name.
- **Serial port.** The appliance writes its identity and parameter errors to the
  serial console (AC-10, AC-15), so each VM gets serial port 0. The lab has not
  tested this yet. `ignore_changes` includes `serial_ports`, so a different
  answer from Prism Central does not change the VM.
- **Deprecated NIC blocks.** Provider 2.5.1 marks `nics.backing_info` and
  `nics.network_info` as deprecated (use `nic_backing_info` and
  `nic_network_info`). The module keeps the old blocks, because the lab ran
  with them. Each plan shows a deprecation warning. Change to the new blocks
  after one lab apply that proves them, and change the `address` output too.
- **Health wait timeout** is 900 s and the poll is 10 s, as constants (the design
  lists no input for them).
- **The drain is one step after the health wait, for all old VMs together.**
  The design drains each old VM before its delete (section 9.3, step 4), and the
  plan puts the drain in a destroy-time step of one resource for each VM. That
  does not work: the old VMs of a new generation are deposed objects
  (`create_before_destroy`), and OpenTofu 1.13 does not run a destroy-time step
  for a deposed object. A test with `terraform_data` showed it: OpenTofu deleted
  the deposed objects and ran none of their destroy-time steps. So
  `terraform_data.drain` runs `drain.sh` when it is created, and each change of
  the VMs replaces it. The script reads which VMs to keep, and drains each member
  of the sessions that is not one of them. The same test showed that OpenTofu
  deletes the old VMs after this step (a new generation, a smaller `vm_count`),
  and that a failed health wait leaves the old VMs and the next apply runs it
  again. The check of step 4.1 becomes "at least `vm_count` VMs of the set are
  HEALTHY" (the old VMs are not counted), and the steps run for all old VMs
  together: the set has its full size before the drain starts, so this is as
  safe and takes the drain time once.
- **No drain at `tofu destroy` and no override of the minimum.** Without a
  destroy-time step, `tofu destroy` deletes the set without a drain. That is the
  intent: no VM is left to take the traffic. The check of step 4.1 then has no
  case where it blocks a delete that the operator wants, so the module needs no
  way to lower the minimum.
- **The VMs of a set match an exact pattern, not a prefix** (review of
  2026-12-11). `vms.tf` gives the pattern `^<name>-[0-9a-f]{8}-[0-9]+$` to
  both scripts. With the prefix `<name>-`, the set `edge` drained the VMs of
  the set `edge-dr`. A member of a session that selects the category and does
  not match is foreign: the health wait and the drain stop and touch nothing.
- **The drain finds the old VMs in the VM list too** (review of 2026-12-11).
  With only the members of the sessions, a change of the category or of the
  VPC, or a drain that stopped after the category removal, gave no old VM.
  OpenTofu then deleted the old VMs with no delay and no shutdown. Now the old
  VMs are the members of the sessions and the VMs whose name matches the
  pattern, minus `DRAIN_KEEP`. The list asks Prism Central for
  `startswith(name,'<name>-')` and the script applies the pattern. Nobody has
  tested this filter on Prism Central yet. If Prism Central refuses it, the
  drain stops (exit 2) and the old VMs stay. A VM with a name of the set that
  is not in the state gets the shutdown, and OpenTofu does not delete it.
- **The check of the HEALTHY VMs comes first**, also when no old VM is left.
  An answer with no sessions, or a list with no `data`, gives 0 HEALTHY VMs,
  so the drain stops. The script also refuses an empty `DRAIN_KEEP` and
  `DRAIN_MIN_HEALTHY` below 1.
- **A list has 50 pages at most** (`LB_MAX_PAGES`). A longer list is an error,
  so a wrong answer cannot loop forever.
- **The removal of the category is tested on Prism Central** (lab, 2026-12-11):
  `POST /api/vmm/v4.0/ahv/config/vms/{extId}/$actions/disassociate-categories`
  with If-Match, NTNX-Request-Id and `{"categories":[{"extId":"<uuid>"}]}`. A
  category that the VM does not have gives HTTP 400, code `VMM-30113`. The
  script sends the request only when a read of the VM just before shows the
  category, and treats each 400 as an error (exit 2): the next apply reads the
  VM again. A second Content-Type header gives HTTP 415, so `pc-api.sh` sends
  one; a test checks it.
- **`drain_delay`** (amendment 1) replaces the `drain` object. The stop timeout
  is `shutdown_timeout` of the current `cloud_config` + 60 s, also for old VMs
  that booted with another value.

## If a problem occurs

- The VM boots with no network: check `is_connected = true` on the NIC.
- Create VM fails on the project: the image and the subnet must belong to the
  project of the VM. Set `project_ext_id` on the image at creation.
- A plan that wants to delete the image of the set: check the description
  filter in `image.tf`.
- A drain that stops after it removed the category of some old VMs: the next
  apply runs it again, and finds those VMs by their names.
- `-target` on the VMs skips the health wait and the drain. The README and
  `docs/nutanix.md` forbid it.
