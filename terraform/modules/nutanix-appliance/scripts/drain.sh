#!/usr/bin/env bash
# Drains the old VMs of a set before OpenTofu deletes them. An old VM is a VM
# whose name matches DRAIN_NAME_PATTERN, or a member of a session that selects
# the category, and that is not in DRAIN_KEEP. The README of the module gives
# the steps.
#
# Environment:
#   DRAIN_KEEP           JSON array of the extIds of the VMs of the set, not empty
#   DRAIN_CATEGORY       extId of the category of the set
#   DRAIN_VPC            extId of the VPC of the subnet
#   DRAIN_NAME_PREFIX    the start of each VM name of the set, for the VM list
#   DRAIN_NAME_PATTERN   each VM name of the set matches it; other members are foreign
#   DRAIN_MIN_HEALTHY    how many VMs of DRAIN_KEEP must be HEALTHY, 1 or more
#   DRAIN_DELAY          seconds from "no session lists an old VM" to the shutdown
#   DRAIN_STOP_TIMEOUT   seconds to wait for the power state OFF
#   DRAIN_POLL (5), DRAIN_GONE_TIMEOUT (300), and the variables of pc-api.sh
#
# Exit: 0 when each old VM is OFF, gone, or still ON after DRAIN_STOP_TIMEOUT
# (OpenTofu then deletes it); 1 when the set is not HEALTHY, a member is
# foreign, a task fails, or a session still lists an old VM; 2 on a bad or
# missing variable or an API error.
set -uo pipefail

log() { printf 'drain: %s\n' "$*" >&2; }

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source-path=SCRIPTDIR source=pc-api.sh
. "$HERE/pc-api.sh"
require DRAIN_KEEP DRAIN_CATEGORY DRAIN_VPC DRAIN_NAME_PREFIX DRAIN_NAME_PATTERN DRAIN_MIN_HEALTHY \
  DRAIN_DELAY DRAIN_STOP_TIMEOUT NUTANIX_ENDPOINT NUTANIX_USERNAME NUTANIX_PASSWORD
POLL="${DRAIN_POLL:-5}" GONE_TIMEOUT="${DRAIN_GONE_TIMEOUT:-300}"
# A bad value must stop the drain: else the drain can find no old VM, and
# OpenTofu deletes the old VMs with no drain.
jq -e 'type == "array" and length > 0 and all(.[]; type == "string")' <<<"$DRAIN_KEEP" >/dev/null 2>&1 ||
  { log "DRAIN_KEEP is not a JSON array of extIds with one or more items"; exit 2; }
for v in DRAIN_DELAY DRAIN_STOP_TIMEOUT GONE_TIMEOUT; do
  [[ "${!v}" =~ ^[0-9]+$ ]] || { log "$v is not a whole number"; exit 2; }
done
for v in DRAIN_MIN_HEALTHY POLL; do
  [[ "${!v}" =~ ^[1-9][0-9]*$ ]] || { log "$v is not a whole number above 0"; exit 2; }
done

# targets SESSIONS: the category targets that select the category.
targets() {
  jq -c --arg cat "$DRAIN_CATEGORY" '[.[].targetsConfig.categoryTargets[]? | select([.matchAll[]?.extId] | index($cat))]' <<<"$1"
}

# healthy_kept TARGETS: the number of NICs of DRAIN_KEEP that are HEALTHY in
# each target.
healthy_kept() {
  jq --argjson keep "$DRAIN_KEEP" '. as $t
    | [$t[].nics[]? | select(.vmReference as $v | $keep | index($v)) | .virtualNicReference] | unique
    | map(select(. as $n | all($t[]; any(.nics[]?; .virtualNicReference == $n and .health == "HEALTHY"))))
    | length' <<<"$1"
}

# old_members TARGETS: the VMs in the targets that are not in DRAIN_KEEP.
old_members() {
  jq -r --argjson keep "$DRAIN_KEEP" '[.[].nics[]?.vmReference] - $keep | unique | .[]' <<<"$1"
}

# old_by_name: the VMs whose name matches DRAIN_NAME_PATTERN and that are not in
# DRAIN_KEEP. The filter of the list reduces the answer; the pattern decides.
old_by_name() {
  local filter all
  filter="$(jq -rn --arg p "$DRAIN_NAME_PREFIX" '"startswith(name,'"'"'\($p)'"'"')" | @uri')"
  all="$(list "$VMS" "\$filter=${filter}")" || return 2
  jq -r --arg p "$DRAIN_NAME_PATTERN" --argjson keep "$DRAIN_KEEP" \
    '[.[] | select((.name // "") | test($p)) | .extId] - $keep | unique | .[]' <<<"$all"
}

# read_vm VM: reads the VM into VM_JSON and its ETag into VM_ETAG. Returns 3
# when the VM is gone.
read_vm() {
  local rc
  VM_JSON="$(api GET "${VMS}/$1")"
  rc=$?
  [ "$rc" -eq 3 ] && return 3
  [ "$rc" -ne 0 ] && exit 2
  VM_ETAG="$(etag)"
}

# post_action VM ACTION [BODY]: posts a VM action with the ETag of the last read
# of the VM, and prints the task.
post_action() {
  local answer task
  answer="$(api POST "${VMS}/$1/\$actions/$2" "${3:-}" "$VM_ETAG")" || exit 2
  task="$(jq -r '.data.extId // empty' <<<"$answer")"
  [ -n "$task" ] || { log "no task in the answer of $2 for VM $1"; exit 2; }
  printf '%s' "$task"
}

power_state() { jq -r '.data.powerState // empty' <<<"$VM_JSON"; }

# This check comes first: a set that is not HEALTHY stops the apply also when
# no old VM is left.
found="$(sessions "$DRAIN_VPC" "$DRAIN_CATEGORY")" || exit 2
targets="$(targets "$found")" || exit 2
healthy="$(healthy_kept "$targets")" || exit 2
if [ "$healthy" -lt "$DRAIN_MIN_HEALTHY" ]; then
  log "$healthy VMs of the set are HEALTHY, $DRAIN_MIN_HEALTHY needed: stop, and keep the old VMs in service"
  exit 1
fi

members="$(old_members "$targets")" || exit 2
old_vms=""
for vm in $members; do
  read_vm "$vm" || continue
  if ! jq -e --arg p "$DRAIN_NAME_PATTERN" '.data.name // "" | test($p)' <<<"$VM_JSON" >/dev/null; then
    log "foreign member: VM $vm ($(jq -r '.data.name // ""' <<<"$VM_JSON")) has the category of the set; remove the category from it"
    exit 1
  fi
  old_vms="$old_vms $vm"
done

# After a change of the category or the VPC, or a drain that stopped, no session
# lists the old VMs. Their names still find them.
named="$(old_by_name)" || exit 2
old_vms="$(printf '%s\n%s\n' "$old_vms" "$named" | tr ' ' '\n' | sed '/^$/d' | sort -u | xargs)"
if [ -z "$old_vms" ]; then
  log "no old VM"
  exit 0
fi
log "old VMs: $old_vms"

for vm in $old_vms; do
  read_vm "$vm" || continue
  if jq -e --arg c "$DRAIN_CATEGORY" 'any(.data.categories[]?; .extId == $c)' <<<"$VM_JSON" >/dev/null; then
    log "remove the category from VM $vm"
    task="$(post_action "$vm" disassociate-categories "$(jq -cn --arg c "$DRAIN_CATEGORY" '{categories: [{extId: $c}]}')")" || exit $?
    wait_task "$task" || exit $?
  fi
done

old_json="$(tr ' ' '\n' <<<"$old_vms" | jq -Rnc '[inputs | select(. != "")]')"
for ((i = 0; ; i++)); do
  found="$(sessions "$DRAIN_VPC" "$DRAIN_CATEGORY")" || exit 2
  listed="$(jq -c --argjson old "$old_json" '[.[].targetsConfig.categoryTargets[]?.nics[]?.vmReference | select(. as $v | $old | index($v))] | unique' <<<"$found")" || exit 2
  [ "$listed" = "[]" ] && break
  if [ $((i * POLL)) -ge "$GONE_TIMEOUT" ]; then
    log "a session still lists $listed after ${GONE_TIMEOUT}s: stop"
    exit 1
  fi
  sleep "$POLL"
done
log "no session lists an old VM; wait ${DRAIN_DELAY}s"
sleep "$DRAIN_DELAY"

for vm in $old_vms; do
  read_vm "$vm" || continue
  if [ "$(power_state)" != OFF ]; then
    log "send an ACPI shutdown to VM $vm"
    post_action "$vm" shutdown >/dev/null || exit $?
  fi
done

for ((i = 0; ; i++)); do
  running=""
  for vm in $old_vms; do
    read_vm "$vm" || continue
    [ "$(power_state)" != OFF ] && running="$running $vm"
  done
  if [ -z "$running" ]; then
    log "each old VM is OFF"
    exit 0
  fi
  if [ $((i * POLL)) -ge "$DRAIN_STOP_TIMEOUT" ]; then
    log "not OFF after ${DRAIN_STOP_TIMEOUT}s:$running; OpenTofu deletes them now"
    exit 0
  fi
  sleep "$POLL"
done
