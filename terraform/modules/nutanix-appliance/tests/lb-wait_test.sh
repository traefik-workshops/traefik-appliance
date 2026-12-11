#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034 # check evaluates the conditions later
# Tests of scripts/lb-wait.sh against a fake curl that answers from a list of
# sessions in the shape that Prism Central gives (fixtures/sessions-list.json),
# changed by each scenario. Usage: bash tests/lb-wait_test.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../scripts/lb-wait.sh"
FIXTURE="$HERE/fixtures/sessions-list.json"
# shellcheck source-path=SCRIPTDIR source=helpers.sh
. "$HERE/helpers.sh"

VPC=10000000-0000-4000-8000-0000000000f1
CAT=10000000-0000-4000-8000-0000000000c1
NIC1=10000000-0000-4000-8000-0000000000a1 VM1=10000000-0000-4000-8000-0000000000b1
NIC2=10000000-0000-4000-8000-0000000000a2 VM2=10000000-0000-4000-8000-0000000000b2

setup_wait() {
  setup
  export LB_CATEGORY=$CAT LB_VPC=$VPC LB_NAME_PATTERN='^edge-lab-[0-9a-f]{8}-[0-9]+$' LB_TIMEOUT=2 LB_POLL=0 LB_BACKOFF=0
  export LB_NICS="[\"$NIC1\",\"$NIC2\"]"
  unset LB_PAGE_LIMIT LB_MAX_PAGES
}

# The list with every NIC of a category target at the given health.
list_with_health() { jq -c --arg h "$1" '.data |= map(if .targetsConfig.categoryTargets then .targetsConfig.categoryTargets |= map(.nics |= map(.health = $h)) else . end)' "$FIXTURE"; }

# A scenario helper that gives each VM a name.
vm_names='vm_body() { case "$1" in *'"$VM1"'*) echo "{\"data\":{\"name\":\"edge-lab-0a1b2c3d-1\"}}";; *'"$VM2"'*) echo "{\"data\":{\"name\":\"edge-lab-0a1b2c3d-2\"}}";; *) echo "{\"data\":{\"name\":\"tenant-vm\"}}";; esac; }'

# A scenario that answers the list from $FAKE_DIR/list.json.
list_scenario() {
  cat >"$FAKE_DIR/scenario.sh" <<EOF
$vm_names
respond() { case "\$2" in *load-balancer-sessions*) BODY=\$(cat "$FAKE_DIR/list.json") ;; *vms/*) BODY=\$(vm_body "\$2") ;; esac; }
EOF
}

run_wait() { bash "$SCRIPT" >"$FAKE_DIR/out" 2>&1; echo $?; }

# ---------------------------------------------------------------------------
test_healthy() {
  setup_wait
  list_with_health HEALTHY >"$FAKE_DIR/list.json"
  list_scenario
  local rc; rc=$(run_wait)
  check healthy_exit_zero '[ "$rc" = 0 ]'
  check healthy_reads_only '[ -z "$(calls '"'"'.method != "GET"'"'"')" ]'
  check healthy_password_not_in_argv '[ -z "$(calls '"'"'.url | contains("s3cret")'"'"')" ]'
  check healthy_password_in_config '[ -n "$(calls '"'"'.config | contains("runner:s3cret")'"'"')" ]'
  check healthy_names_the_session '[ -n "$(grep "edge-lab" "$FAKE_DIR/out")" ]'
}

test_password_escaped() {
  setup_wait
  list_with_health HEALTHY >"$FAKE_DIR/list.json"
  list_scenario
  export NUTANIX_PASSWORD='pa\ss"word' NUTANIX_INSECURE=True
  local rc; rc=$(run_wait)
  check password_escaped_exit_zero '[ "$rc" = 0 ]'
  check password_escaped_in_config '[ "$(calls '"'"'.config != ""'"'"' | head -1 | jq -r .config)" = '"'"'user = "runner:pa\\ss\"word"'"'"' ]'
  check insecure_accepts_true_in_any_case '[ -n "$(calls '"'"'.insecure == true'"'"')" ]'
}

test_unhealthy_then_healthy() {
  setup_wait
  list_with_health UNHEALTHY >"$FAKE_DIR/list-1.json"
  list_with_health HEALTHY >"$FAKE_DIR/list-2.json"
  cat >"$FAKE_DIR/scenario.sh" <<EOF
$vm_names
respond() {
  case "\$2" in
    *load-balancer-sessions*)
      if [ "\$(next list)" -lt 3 ]; then BODY=\$(cat "$FAKE_DIR/list-1.json"); else BODY=\$(cat "$FAKE_DIR/list-2.json"); fi ;;
    *vms/*) BODY=\$(vm_body "\$2") ;;
  esac
}
EOF
  export LB_TIMEOUT=30
  local rc; rc=$(run_wait)
  check pending_then_healthy_exit_zero '[ "$rc" = 0 ]'
  check pending_then_healthy_polled '[ "$(cat "$FAKE_DIR/n.list")" -ge 3 ]'
}

test_new_nic_not_listed_yet() {
  setup_wait
  list_with_health HEALTHY >"$FAKE_DIR/list.json"
  list_scenario
  export LB_NICS="[\"$NIC1\",\"10000000-0000-4000-8000-0000000000a3\"]"
  local rc; rc=$(run_wait)
  check not_listed_exit_one '[ "$rc" = 1 ]'
  check not_listed_names_the_nic '[ -n "$(grep -F "0000000000a3" "$FAKE_DIR/out")" ]'
}

test_unhealthy_on_one_port() {
  setup_wait
  # A second category target for port 80, where NIC2 is UNHEALTHY.
  list_with_health HEALTHY | jq -c --arg n "$NIC2" '.data[0].targetsConfig.categoryTargets += [(.data[0].targetsConfig.categoryTargets[0] | .port = 80 | .nics |= map(.port = 80 | if .virtualNicReference == $n then .health = "UNHEALTHY" else . end))]' >"$FAKE_DIR/list.json"
  list_scenario
  local rc; rc=$(run_wait)
  check one_port_unhealthy_exit_one '[ "$rc" = 1 ]'
  check one_port_unhealthy_names_the_nic '[ -n "$(grep -F "not HEALTHY after 2s: [\"$NIC2\"]" "$FAKE_DIR/out")" ]'
}

test_timeout() {
  setup_wait
  list_with_health UNHEALTHY >"$FAKE_DIR/list.json"
  list_scenario
  local rc; rc=$(run_wait)
  check timeout_exit_one '[ "$rc" = 1 ]'
  check timeout_names_pending '[ -n "$(grep -F "not HEALTHY after 2s: [\"$NIC1\",\"$NIC2\"]" "$FAKE_DIR/out")" ]'
}

test_no_session() {
  setup_wait
  list_with_health HEALTHY >"$FAKE_DIR/list.json"
  list_scenario
  export LB_CATEGORY=00000000-0000-0000-0000-000000000000
  local rc; rc=$(run_wait)
  check no_session_exit_one '[ "$rc" = 1 ]'
  check no_session_says_why '[ -n "$(grep -i "no load balancer session" "$FAKE_DIR/out")" ]'
}

test_other_vpc_ignored() {
  setup_wait
  list_with_health HEALTHY >"$FAKE_DIR/list.json"
  list_scenario
  export LB_VPC=00000000-0000-0000-0000-0000000000f9
  local rc; rc=$(run_wait)
  check other_vpc_exit_one '[ "$rc" = 1 ]'
}

test_foreign_target() {
  setup_wait
  list_with_health HEALTHY >"$FAKE_DIR/list.json"
  list_scenario
  export LB_NAME_PATTERN='^other-[0-9a-f]{8}-[0-9]+$'
  local rc; rc=$(run_wait)
  check foreign_exit_one '[ "$rc" = 1 ]'
  check foreign_says_why '[ -n "$(grep -i "foreign" "$FAKE_DIR/out")" ]'
}

test_other_set_is_foreign() {
  setup_wait
  list_with_health HEALTHY >"$FAKE_DIR/list.json"
  # A VM of the set edge-lab-dr has a name that starts with "edge-lab-".
  vm_names="${vm_names/edge-lab-0a1b2c3d-2/edge-lab-dr-0a1b2c3d-2}" list_scenario
  local rc; rc=$(run_wait)
  check other_set_exit_one '[ "$rc" = 1 ]'
  check other_set_says_why '[ -n "$(grep -F "edge-lab-dr-0a1b2c3d-2" "$FAKE_DIR/out")" ]'
}

test_page_limit() {
  setup_wait
  list_with_health HEALTHY >"$FAKE_DIR/list.json"
  list_scenario
  # Each page is full, so the list never ends.
  export LB_PAGE_LIMIT=1 LB_MAX_PAGES=4
  local rc; rc=$(run_wait)
  check page_limit_exit_two '[ "$rc" = 2 ]'
  check page_limit_stops '[ "$(count '"'"'.url | contains("load-balancer-sessions")'"'"')" = 4 ]'
  check page_limit_says_why '[ -n "$(grep -F "more than 4 pages" "$FAKE_DIR/out")" ]'
}

test_rate_limit_then_ok() {
  setup_wait
  list_with_health HEALTHY >"$FAKE_DIR/list.json"
  cat >"$FAKE_DIR/scenario.sh" <<EOF
$vm_names
respond() {
  case "\$2" in
    *load-balancer-sessions*)
      if [ "\$(next list)" = 1 ]; then CODE=429; BODY='{"data":{"error":[{"code":"PLAT-10003"}]}}'; else BODY=\$(cat "$FAKE_DIR/list.json"); fi ;;
    *vms/*) BODY=\$(vm_body "\$2") ;;
  esac
}
EOF
  local rc; rc=$(run_wait)
  check rate_limit_retried_exit_zero '[ "$rc" = 0 ]'
}

test_api_error() {
  setup_wait
  cat >"$FAKE_DIR/scenario.sh" <<EOF
respond() { CODE=403; BODY='{"data":{"error":[{"message":"forbidden"}]}}'; }
EOF
  local rc; rc=$(run_wait)
  check api_error_exit_two '[ "$rc" = 2 ]'
}

test_paging() {
  setup_wait
  list_with_health HEALTHY >"$FAKE_DIR/list.json"
  jq -c '.data |= [.[1]]' "$FAKE_DIR/list.json" >"$FAKE_DIR/page0.json"
  jq -c '.data |= [.[0]]' "$FAKE_DIR/list.json" >"$FAKE_DIR/page1.json"
  cat >"$FAKE_DIR/scenario.sh" <<EOF
$vm_names
respond() {
  case "\$2" in
    *page=0*) BODY=\$(cat "$FAKE_DIR/page0.json") ;;
    *page=1*) BODY=\$(cat "$FAKE_DIR/page1.json") ;;
    *load-balancer-sessions*) BODY='{"data":[]}' ;;
    *vms/*) BODY=\$(vm_body "\$2") ;;
  esac
}
EOF
  export LB_PAGE_LIMIT=1
  local rc; rc=$(run_wait)
  check paging_finds_second_page '[ "$rc" = 0 ]'
}

test_usage() {
  setup_wait
  unset LB_CATEGORY
  local rc; rc=$(run_wait)
  check usage_exit_two '[ "$rc" = 2 ]'
}

test_no_endpoint() {
  setup_wait
  unset NUTANIX_ENDPOINT
  local rc; rc=$(run_wait)
  check no_endpoint_exit_two '[ "$rc" = 2 ]'
  check no_endpoint_says_why '[ -n "$(grep "NUTANIX_ENDPOINT is not set" "$FAKE_DIR/out")" ]'
}

test_healthy
test_password_escaped
test_unhealthy_then_healthy
test_new_nic_not_listed_yet
test_unhealthy_on_one_port
test_timeout
test_no_session
test_other_vpc_ignored
test_foreign_target
test_other_set_is_foreign
test_page_limit
test_rate_limit_then_ok
test_api_error
test_paging
test_usage
test_no_endpoint

finish
