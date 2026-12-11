# What Traefik does with a commit that it cannot load

Date: 2026-12-10.

## Task

The apply step does not trust a reload. It reads the revision probe until the
probe shows the new revision (design section 8.4). The `config` VM test checks
this with three kinds of bad commits.

## Results

| Commit | Who refuses it | Result on the VM in service |
| --- | --- | --- |
| A dynamic file that is not valid YAML | the apply step (snapshot check) | The revision stays. `X-Appliance-Config-Refused` shows the commit at once. |
| A router with an unknown key (`unknownKey: x`) | Traefik | Traefik logs `Error while building configuration` and keeps the old configuration. The probe does not show the commit, so after 15 s the apply step puts the last good snapshot back and refuses the commit. |

The checks of the apply step do not know the Traefik schema. So a commit that is
valid YAML but not a valid Traefik file costs one probe timeout (15 s) before it
is refused. During that time, Traefik serves the last good revision.

An earlier version of the test committed a file with the text `http: {}`. Traefik
logs `http cannot be a standalone element` for it. A node that booted for the
first time with that commit did not open its gate: the file provider did not
start, so the router of the revision probe did not exist, and the probe did not
answer. The apply step stops Traefik after 60 s in that case (unit test
`test_first_boot_bad_revision_keeps_traefik_stopped`); the VM test waited only
40 s.

## A test problem that looked like an appliance problem

The `gate` subtest sends SIGSTOP to Traefik. In one run, it did this 0.5 s after
Traefik loaded a new revision, but before the apply step read the probe. The
apply step then waited 15 s, refused a good revision, and put the old one back.
The test now waits until `state.json` records the result before the next step.

An operator who stops Traefik during an apply gets the same result. This is
correct: the apply step did not see the revision load.

## If the problem occurs again

Read the Traefik log with `journalctl -u traefik`, and the apply results with
`journalctl -u appliance-apply -u appliance-apply-boot`.
