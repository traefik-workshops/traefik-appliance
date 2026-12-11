# 2026-12-10: the module nutanix-flow-lb

## Task

Port the category and the load balancer session of the earlier lab code into a
generic module: inputs `name`, `vpc_ext_id`, `vip`, `ports`, `health`.

## Decisions and changes from the plan

- **No output `session_ext_id`.** The nutanix provider 2.5.1 has no resource and
  no data source for a load balancer session (the latest 2.x is 2.5.1). The
  script creates the session, so OpenTofu does not know its extId. A second
  provider (`hashicorp/external`) could read it, but each plan would then call
  Prism Central. The module gives `session_name`. The module
  `nutanix-appliance` finds the sessions by the category in the VPC of its
  subnet, as the lab code does. This also works after a replacement of the
  session, which gives it a new extId, and with one session for each port if
  one session cannot serve several ports.
- **No `health.protocol`.** The v4 `HealthCheck` object has only
  `intervalSecs`, `timeoutSecs`, `successThreshold` and `failureThreshold`. The
  check uses the protocol of the listener.
- **One protocol for each session.** The listener has one `protocol`. The input
  `ports` takes a protocol for each port, and a validation refuses a mix.
- **Several ports.** The listener gets one port range for each port, and the
  targets get one category target for each port. A test on Flow must show
  that Flow sends a connection on port A to port A of a member. If not, use one
  session for each port.
- **The health check defaults** are those of the design (3 successes), not those
  of the lab code (2 successes).
- **The identity of a session** in `lb-session.sh` now sorts the ports and the
  targets, and compares the protocol. Without the sort, an API that gives the
  ports in another order makes the script replace a session that is correct.

## If a problem occurs

- A session that the script replaces at each apply: compare the output of the
  `identity` function for the spec and for the session that the API gives.
- `NETWORKING-10007`: a write without the header `NTNX-Request-Id`.
