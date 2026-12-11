#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034 # check evaluates the conditions later
# Tests of scripts/drain.sh against a fake curl and a fake sleep. The fake sleep
# returns at once and records its argument in calls.jsonl, so a test can check
# the order of the steps. Usage: bash tests/drain_test.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../scripts/drain.sh"
SESSIONS_FIXTURE="$HERE/fixtures/sessions-list.json"
VM_FIXTURE="$HERE/fixtures/drain/vm.json"
# shellcheck source-path=SCRIPTDIR source=helpers.sh
. "$HERE/helpers.sh"

VPC=10000000-0000-4000-8000-0000000000f1
CAT=10000000-0000-4000-8000-0000000000c1
# The old VMs 1 and 2 are in the fixture; the new VMs 3 and 4 are the set now.
VM1=10000000-0000-4000-8000-0000000000b1 VM2=10000000-0000-4000-8000-0000000000b2
NIC3=10000000-0000-4000-8000-0000000000a3 VM3=10000000-0000-4000-8000-0000000000b3
NIC4=10000000-0000-4000-8000-0000000000a4 VM4=10000000-0000-4000-8000-0000000000b4
# A VM of the set edge-lab-dr: its name starts with "edge-lab-" too.
VM5=10000000-0000-4000-8000-0000000000b5

DISASSOCIATE='.method == "POST" and (.url | endswith("$actions/disassociate-categories"))'
SHUTDOWN='.method == "POST" and (.url | endswith("$actions/shutdown"))'
SESSION_READ='.method == "GET" and (.url | contains("load-balancer-sessions"))'
VM_LIST='.method == "GET" and (.url | contains("/vms?"))'

setup_drain() {
  setup
  printf '#!%s\n' "$BASH" >"$FAKE_DIR/bin/sleep"
  cat >>"$FAKE_DIR/bin/sleep" <<'FAKE'
jq -cn --arg s "$1" '{method:"SLEEP", url:$s}' >>"$FAKE_DIR/calls.jsonl"
FAKE
  chmod +x "$FAKE_DIR/bin/sleep"
  export DRAIN_KEEP="[\"$VM3\",\"$VM4\"]" DRAIN_CATEGORY=$CAT DRAIN_VPC=$VPC
  export DRAIN_NAME_PREFIX=edge-lab- DRAIN_NAME_PATTERN='^edge-lab-[0-9a-f]{8}-[0-9]+$'
  export DRAIN_MIN_HEALTHY=2 DRAIN_DELAY=25 DRAIN_STOP_TIMEOUT=90 DRAIN_POLL=5 DRAIN_GONE_TIMEOUT=300
  export LB_BACKOFF=0 LB_TASK_POLL=0
  unset LB_PAGE_LIMIT LB_MAX_PAGES
  jq -c --arg n3 "$NIC3" --arg v3 "$VM3" --arg n4 "$NIC4" --arg v4 "$VM4" \
    '.data[0].targetsConfig.categoryTargets[0].nics += [{vmReference:$v3, virtualNicReference:$n3, port:443, health:"HEALTHY"}, {vmReference:$v4, virtualNicReference:$n4, port:443, health:"HEALTHY"}]' \
    "$SESSIONS_FIXTURE" >"$FAKE_DIR/with-new.json"
  jq -c '.data[0].targetsConfig.categoryTargets[0].nics |= map(select(.vmReference | test("b[34]$")))' \
    "$FAKE_DIR/with-new.json" >"$FAKE_DIR/without-old.json"
  jq -c '.data[0].targetsConfig.categoryTargets[0].nics |= map(if (.vmReference | test("b[34]$")) then .health = "UNHEALTHY" else . end)' \
    "$FAKE_DIR/with-new.json" >"$FAKE_DIR/new-unhealthy.json"
  jq -c '.data[0].targetsConfig.categoryTargets[0].nics |= map(.health = "UNHEALTHY")' \
    "$FAKE_DIR/without-old.json" >"$FAKE_DIR/only-new-unhealthy.json"
  # A second port: the new VMs are HEALTHY on 443 and UNHEALTHY on 80.
  jq -c '.data[0].targetsConfig.categoryTargets += [.data[0].targetsConfig.categoryTargets[0]
    | .port = 80 | .nics |= map(.port = 80 | if (.vmReference | test("b[34]$")) then .health = "UNHEALTHY" else . end)]' \
    "$FAKE_DIR/with-new.json" >"$FAKE_DIR/new-unhealthy-on-80.json"
  echo '{}' >"$FAKE_DIR/no-data.json"
  vm_file "$VM1" edge-lab-0a1b2c3d-1
  vm_file "$VM2" edge-lab-0a1b2c3d-2
  vm_file "$VM3" edge-lab-1f2e3d4c-1
  vm_file "$VM4" edge-lab-1f2e3d4c-2
  echo '{"data":{"status":"SUCCEEDED"}}' >"$FAKE_DIR/task.json"
}

# vm_file ID NAME: a VM that the fake answers, ON, with the category.
vm_file() {
  jq -c --arg id "$1" --arg name "$2" '.data.extId = $id | .data.name = $name' "$VM_FIXTURE" >"$FAKE_DIR/vm-$1.json"
}

# vm_edit ID JQ_FILTER: changes the VM that the fake answers.
vm_edit() { jq -c "$2" "$FAKE_DIR/vm-$1.json" >"$FAKE_DIR/x" && mv "$FAKE_DIR/x" "$FAKE_DIR/vm-$1.json"; }

# scenario BEFORE AFTER [GONE_AFTER] [OFF_AFTER]: the sessions answer BEFORE
# until a category is removed, then BEFORE for GONE_AFTER more reads (default
# 0), then AFTER. With the file no-removal, the sessions answer AFTER. The VM
# list gives each vm-<id>.json. A VM answers from vm-<id>.json, or 404 without
# that file; it is OFF after OFF_AFTER reads that follow its shutdown (default
# 1; never: -1).
scenario() {
  local before="$1" after="$2" gone_after="${3:-0}" off_after="${4:-1}"
  cat >"$FAKE_DIR/scenario.sh" <<EOF
respond() {
  local vm="\${2##*/vms/}"
  vm="\${vm%%/*}"
  case "\$1 \$2" in
    "GET "*"load-balancer-sessions"*)
      if [ -f "$FAKE_DIR/no-removal" ] || { ls "$FAKE_DIR"/removed-* >/dev/null 2>&1 && [ "\$(next gone)" -gt "$gone_after" ]; }; then BODY=\$(cat "$FAKE_DIR/$after.json"); else BODY=\$(cat "$FAKE_DIR/$before.json"); fi ;;
    "GET "*"/vms?"*)
      if [ -f "$FAKE_DIR/list-code" ]; then CODE=\$(cat "$FAKE_DIR/list-code"); BODY='{"data":{"error":[{"message":"bad filter"}]}}'; return; fi
      BODY=\$(cat "$FAKE_DIR"/vm-*.json | jq -cs '{data: map(.data)}') ;;
    "GET "*"/vms/"*)
      if [ ! -f "$FAKE_DIR/vm-\$vm.json" ]; then CODE=404; BODY='{}'; return; fi
      ETAG="etag-\$vm-\$(next "etag-\$vm")"
      BODY=\$(cat "$FAKE_DIR/vm-\$vm.json")
      if [ -f "$FAKE_DIR/shutdown-\$vm" ] && [ "$off_after" -ge 0 ] && [ "\$(next "off-\$vm")" -gt "$off_after" ]; then BODY=\$(jq -c '.data.powerState = "OFF"' <<<"\$BODY"); fi ;;
    "POST "*'\$actions/disassociate-categories')
      if [ -f "$FAKE_DIR/remove-refused" ]; then CODE=400; BODY=\$(cat "$FAKE_DIR/remove-refused"); return; fi
      touch "$FAKE_DIR/removed-\$vm"; CODE=202; BODY="{\"data\":{\"extId\":\"task-cat-\$vm\"}}" ;;
    "POST "*'\$actions/shutdown')
      touch "$FAKE_DIR/shutdown-\$vm"; CODE=202; BODY="{\"data\":{\"extId\":\"task-off-\$vm\"}}" ;;
    "GET "*"/tasks/"*) BODY=\$(cat "$FAKE_DIR/task.json") ;;
  esac
}
EOF
}

run_drain() { bash "$SCRIPT" >"$FAKE_DIR/out" 2>&1; echo $?; }

# position JQ_FILTER first|last: the 1-based position of a call in calls.jsonl.
position() { jq -s "to_entries | map(select(.value | $1)) | $2.key + 1" "$FAKE_DIR/calls.jsonl"; }

# on_vm ID: a jq condition on the URL of a call to the VM.
on_vm() { printf '(.url | contains("/vms/%s"))' "$1"; }

# ---------------------------------------------------------------------------
test_bad_input() {
  local pair name value rc
  for pair in 'DRAIN_KEEP=not json' 'DRAIN_KEEP=[]' 'DRAIN_MIN_HEALTHY=two' 'DRAIN_MIN_HEALTHY=0' 'DRAIN_POLL=0'; do
    setup_drain
    scenario with-new without-old
    name="${pair%%=*}" value="${pair#*=}"
    export "$name=$value"
    rc=$(run_drain)
    check "bad_input_exit_two ($pair)" '[ "$rc" = 2 ]'
    check "bad_input_no_call ($pair)" '[ ! -s "$FAKE_DIR/calls.jsonl" ]'
  done
}

test_sessions_not_json() {
  setup_drain
  echo 'oops' >"$FAKE_DIR/with-new.json"
  scenario with-new without-old
  local rc; rc=$(run_drain)
  check not_json_exit_two '[ "$rc" = 2 ]'
  check not_json_bounded '[ "$(count "$SESSION_READ")" -le 1 ]'
  check not_json_no_write '[ "$(count '"'"'.method == "POST"'"'"')" = 0 ]'
}

test_no_session_data() {
  setup_drain
  scenario no-data no-data
  local rc; rc=$(run_drain)
  check no_data_exit_one '[ "$rc" = 1 ]'
  check no_data_no_write '[ "$(count '"'"'.method == "POST"'"'"')" = 0 ]'
  check no_data_says_why '[ -n "$(grep -F "0 VMs of the set are HEALTHY, 2 needed" "$FAKE_DIR/out")" ]'
}

test_refuses_when_set_not_healthy() {
  setup_drain
  scenario new-unhealthy without-old
  local rc; rc=$(run_drain)
  check unhealthy_exit_one '[ "$rc" = 1 ]'
  check unhealthy_writes_nothing '[ "$(count '"'"'.method == "POST"'"'"')" = 0 ]'
  check unhealthy_says_why '[ -n "$(grep -F "0 VMs of the set are HEALTHY, 2 needed" "$FAKE_DIR/out")" ]'
}

test_refuses_when_unhealthy_on_one_port() {
  setup_drain
  scenario new-unhealthy-on-80 without-old
  local rc; rc=$(run_drain)
  check one_port_exit_one '[ "$rc" = 1 ]'
  check one_port_writes_nothing '[ "$(count '"'"'.method == "POST"'"'"')" = 0 ]'
}

test_refuses_when_not_healthy_and_no_old_vm() {
  setup_drain
  rm "$FAKE_DIR/vm-$VM1.json" "$FAKE_DIR/vm-$VM2.json"
  scenario only-new-unhealthy only-new-unhealthy
  local rc; rc=$(run_drain)
  check no_old_unhealthy_exit_one '[ "$rc" = 1 ]'
}

test_removes_category_from_each_old_vm() {
  setup_drain
  scenario with-new without-old
  local rc; rc=$(run_drain)
  check remove_exit_zero '[ "$rc" = 0 ]'
  check remove_two_calls '[ "$(count "$DISASSOCIATE")" = 2 ]'
  check remove_vm1 '[ "$(count "$DISASSOCIATE and $(on_vm "$VM1/")")" = 1 ]'
  check remove_vm2 '[ "$(count "$DISASSOCIATE and $(on_vm "$VM2/")")" = 1 ]'
  check remove_body '[ "$(calls "$DISASSOCIATE" | jq -c ".body | fromjson" | sort -u)" = "{\"categories\":[{\"extId\":\"$CAT\"}]}" ]'
  check remove_if_match_of_that_vm '[ "$(count "$DISASSOCIATE and $(on_vm "$VM1/") and (.headers | any(startswith(\"If-Match: etag-$VM1-\")))")" = 1 ]'
  check remove_request_id '[ "$(count "$DISASSOCIATE and (.headers | any(startswith(\"NTNX-Request-Id: \")))")" = 2 ]'
  check remove_one_content_type '[ "$(count "$DISASSOCIATE and ([.headers[] | select(ascii_downcase | startswith(\"content-type:\"))] | length == 1)")" = 2 ]'
  check remove_waits_for_tasks '[ "$(count '"'"'.method == "GET" and (.url | contains("/tasks/task-cat-"))'"'"')" = 2 ]'
  check remove_leaves_new_vms '[ "$(count "$(on_vm "$VM3") or $(on_vm "$VM4")")" = 0 ]'
  check remove_leaves_other_sessions '[ "$(count '"'"'.url | contains("0000000000b9")'"'"')" = 0 ]'
  check list_filters_by_prefix '[ "$(count "$VM_LIST and (.url | contains(\"\$filter=startswith%28name%2C%27edge-lab-%27%29\"))")" -ge 1 ]'
  check remove_password_not_in_argv '[ -z "$(calls '"'"'(.url + .body) | contains("s3cret")'"'"')" ]'
}

test_waits_until_members_gone() {
  setup_drain
  scenario with-new without-old 2
  local rc; rc=$(run_drain)
  check gone_exit_zero '[ "$rc" = 0 ]'
  check gone_reads_until_absent '[ "$(cat "$FAKE_DIR/n.gone")" = 3 ]'
  check gone_one_drain_delay '[ "$(count '"'"'.method == "SLEEP" and .url == "25"'"'"')" = 1 ]'
  local last_read delay first_shutdown
  last_read=$(position "$SESSION_READ" last)
  delay=$(position '.method == "SLEEP" and .url == "25"' first)
  first_shutdown=$(position "$SHUTDOWN" first)
  check gone_then_drain_delay '[ "$delay" -gt "$last_read" ]'
  check drain_delay_then_shutdown '[ "$first_shutdown" -gt "$delay" ]'
}

test_member_never_gone() {
  setup_drain
  scenario with-new with-new
  export DRAIN_GONE_TIMEOUT=20
  local rc; rc=$(run_drain)
  check never_gone_exit_one '[ "$rc" = 1 ]'
  check never_gone_no_shutdown '[ "$(count "$SHUTDOWN")" = 0 ]'
  check never_gone_bounded '[ "$(count "$SESSION_READ")" -le 7 ]'
  check never_gone_says_why '[ -n "$(grep -F "still lists" "$FAKE_DIR/out")" ]'
}

test_sends_acpi_shutdown() {
  setup_drain
  scenario with-new without-old 0 2
  local rc; rc=$(run_drain)
  check shutdown_exit_zero '[ "$rc" = 0 ]'
  check shutdown_each_old_vm '[ "$(count "$SHUTDOWN")" = 2 ]'
  check shutdown_if_match '[ "$(count "$SHUTDOWN and $(on_vm "$VM2/") and (.headers | any(startswith(\"If-Match: etag-$VM2-\")))")" = 1 ]'
  check shutdown_request_id '[ "$(count "$SHUTDOWN and (.headers | any(startswith(\"NTNX-Request-Id: \")))")" = 2 ]'
  check shutdown_waits_for_off '[ "$(cat "$FAKE_DIR/n.off-$VM1")" -ge 3 ] && [ "$(cat "$FAKE_DIR/n.off-$VM2")" -ge 3 ]'
  check shutdown_no_power_off '[ "$(count '"'"'.url | endswith("power-off")'"'"')" = 0 ]'
  check shutdown_says_off '[ -n "$(grep -F "each old VM is OFF" "$FAKE_DIR/out")" ]'
}

test_times_out_cleanly() {
  setup_drain
  scenario with-new without-old 0 -1
  export DRAIN_STOP_TIMEOUT=30
  local rc; rc=$(run_drain)
  check stop_timeout_exit_zero '[ "$rc" = 0 ]'
  check stop_timeout_bounded '[ "$(count '"'"'.method == "SLEEP" and .url == "5"'"'"')" -le 7 ]'
  check stop_timeout_says_why '[ -n "$(grep -F "not OFF after 30s" "$FAKE_DIR/out")" ]'
}

test_no_old_vm() {
  setup_drain
  rm "$FAKE_DIR/vm-$VM1.json" "$FAKE_DIR/vm-$VM2.json"
  scenario without-old without-old
  local rc; rc=$(run_drain)
  check no_old_exit_zero '[ "$rc" = 0 ]'
  check no_old_no_write '[ "$(count '"'"'.method == "POST"'"'"')" = 0 ]'
  check no_old_no_delay '[ "$(count '"'"'.method == "SLEEP" and .url == "25"'"'"')" = 0 ]'
}

# After a drain that stopped after the category removal, or after a change of
# the category: no session lists the old VMs, and they have no category.
test_old_vms_not_in_a_session() {
  setup_drain
  vm_edit "$VM1" '.data.categories = []'
  vm_edit "$VM2" '.data.categories = []'
  touch "$FAKE_DIR/no-removal"
  scenario without-old without-old
  local rc; rc=$(run_drain)
  check not_member_exit_zero '[ "$rc" = 0 ]'
  check not_member_no_remove '[ "$(count "$DISASSOCIATE")" = 0 ]'
  check not_member_one_delay '[ "$(count '"'"'.method == "SLEEP" and .url == "25"'"'"')" = 1 ]'
  check not_member_shutdown_each '[ "$(count "$SHUTDOWN")" = 2 ]'
}

test_old_vm_already_gone() {
  setup_drain
  rm "$FAKE_DIR/vm-$VM1.json"
  scenario with-new without-old
  local rc; rc=$(run_drain)
  check gone_vm_exit_zero '[ "$rc" = 0 ]'
  check gone_vm_no_write '[ "$(count ".method == \"POST\" and $(on_vm "$VM1/")")" = 0 ]'
  check gone_vm_other_drained '[ "$(count "$SHUTDOWN and $(on_vm "$VM2/")")" = 1 ]'
}

test_category_already_removed() {
  setup_drain
  vm_edit "$VM1" '.data.categories = []'
  scenario with-new without-old
  local rc; rc=$(run_drain)
  check no_category_exit_zero '[ "$rc" = 0 ]'
  check no_category_no_remove '[ "$(count "$DISASSOCIATE and $(on_vm "$VM1/")")" = 0 ]'
  check no_category_still_shutdown '[ "$(count "$SHUTDOWN and $(on_vm "$VM1/")")" = 1 ]'
}

test_already_off() {
  setup_drain
  vm_edit "$VM1" '.data.powerState = "OFF"'
  scenario with-new without-old
  local rc; rc=$(run_drain)
  check off_exit_zero '[ "$rc" = 0 ]'
  check off_no_shutdown '[ "$(count "$SHUTDOWN and $(on_vm "$VM1/")")" = 0 ]'
  check off_other_shutdown '[ "$(count "$SHUTDOWN and $(on_vm "$VM2/")")" = 1 ]'
}

test_foreign_member() {
  setup_drain
  vm_edit "$VM2" '.data.name = "database-1"'
  scenario with-new without-old
  local rc; rc=$(run_drain)
  check foreign_exit_one '[ "$rc" = 1 ]'
  check foreign_writes_nothing '[ "$(count '"'"'.method == "POST"'"'"')" = 0 ]'
  check foreign_says_which '[ -n "$(grep -F "database-1" "$FAKE_DIR/out")" ]'
}

test_member_of_another_set() {
  setup_drain
  vm_edit "$VM2" '.data.name = "edge-lab-dr-0a1b2c3d-2"'
  scenario with-new without-old
  local rc; rc=$(run_drain)
  check other_set_member_exit_one '[ "$rc" = 1 ]'
  check other_set_member_writes_nothing '[ "$(count '"'"'.method == "POST"'"'"')" = 0 ]'
  check other_set_member_says_which '[ -n "$(grep -F "edge-lab-dr-0a1b2c3d-2" "$FAKE_DIR/out")" ]'
}

test_vm_of_another_set_in_the_list() {
  setup_drain
  vm_file "$VM5" edge-lab-dr-0a1b2c3d-1
  scenario with-new without-old
  local rc; rc=$(run_drain)
  check other_set_list_exit_zero '[ "$rc" = 0 ]'
  check other_set_list_untouched '[ "$(count "$(on_vm "$VM5")")" = 0 ]'
  check other_set_list_old_drained '[ "$(count "$SHUTDOWN")" = 2 ]'
}

test_vm_list_refused() {
  setup_drain
  echo 400 >"$FAKE_DIR/list-code"
  scenario with-new without-old
  local rc; rc=$(run_drain)
  check list_refused_exit_two '[ "$rc" = 2 ]'
  check list_refused_no_write '[ "$(count '"'"'.method == "POST"'"'"')" = 0 ]'
}

# Prism Central answers VMM-30113 for a category that the VM does not have.
# The drain stops: the next apply reads the VM again.
test_remove_refused() {
  setup_drain
  echo '{"data":{"error":[{"code":"VMM-30113","message":"The value was not found"}]}}' >"$FAKE_DIR/remove-refused"
  scenario with-new without-old
  local rc; rc=$(run_drain)
  check remove_refused_exit_two '[ "$rc" = 2 ]'
  check remove_refused_no_shutdown '[ "$(count "$SHUTDOWN")" = 0 ]'
  check remove_refused_shows_code '[ -n "$(grep -F "VMM-30113" "$FAKE_DIR/out")" ]'
}

test_remove_task_failed() {
  setup_drain
  scenario with-new without-old
  echo '{"data":{"status":"FAILED","errorMessages":[{"message":"denied"}]}}' >"$FAKE_DIR/task.json"
  local rc; rc=$(run_drain)
  check task_failed_exit_one '[ "$rc" = 1 ]'
  check task_failed_no_shutdown '[ "$(count "$SHUTDOWN")" = 0 ]'
  check task_failed_shows_error '[ -n "$(grep -F "denied" "$FAKE_DIR/out")" ]'
}

test_usage() {
  setup_drain
  scenario with-new without-old
  unset DRAIN_NAME_PATTERN
  local rc; rc=$(run_drain)
  check usage_exit_two '[ "$rc" = 2 ]'
  check usage_no_call '[ ! -s "$FAKE_DIR/calls.jsonl" ]'
}

test_bad_input
test_sessions_not_json
test_no_session_data
test_refuses_when_set_not_healthy
test_refuses_when_unhealthy_on_one_port
test_refuses_when_not_healthy_and_no_old_vm
test_removes_category_from_each_old_vm
test_waits_until_members_gone
test_member_never_gone
test_sends_acpi_shutdown
test_times_out_cleanly
test_no_old_vm
test_old_vms_not_in_a_session
test_old_vm_already_gone
test_category_already_removed
test_already_off
test_foreign_member
test_member_of_another_set
test_vm_of_another_set_in_the_list
test_vm_list_refused
test_remove_refused
test_remove_task_failed
test_usage

finish
