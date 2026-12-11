#!/usr/bin/env bash
# Waits, by reading only, until the new VMs are HEALTHY in each load balancer
# session that selects their category. It never writes to Prism Central.
#
# Environment:
#   LB_CATEGORY      extId of the category of the set
#   LB_VPC           extId of the VPC of the subnet
#   LB_NICS          JSON array of the NIC extIds of the new VMs
#   LB_NAME_PATTERN  each target VM name matches it, or it is foreign
#   LB_TIMEOUT (900) LB_POLL (10), and the variables of pc-api.sh
#
# Exit: 0 when each NIC is HEALTHY in each category target of each such session;
# 1 on timeout, when no session selects the category, or on a foreign target;
# 2 on a missing variable or an API error.
set -uo pipefail

log() { printf 'lb-wait: %s\n' "$*" >&2; }

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source-path=SCRIPTDIR source=pc-api.sh
. "$HERE/pc-api.sh"
require LB_CATEGORY LB_VPC LB_NICS LB_NAME_PATTERN NUTANIX_ENDPOINT NUTANIX_USERNAME NUTANIX_PASSWORD
TIMEOUT="${LB_TIMEOUT:-900}" POLL="${LB_POLL:-10}"

KNOWN_VMS=" "

# check_targets SESSIONS: fails when a target VM is not a VM of the set.
check_targets() {
  local vm answer name rc
  for vm in $(jq -r --arg cat "$LB_CATEGORY" '[.[].targetsConfig.categoryTargets[]? | select([.matchAll[]?.extId] | index($cat)) | .nics[]?.vmReference] | unique | .[]' <<<"$1"); do
    [[ "$KNOWN_VMS" == *" $vm "* ]] && continue
    answer="$(api GET "${VMS}/${vm}")"
    rc=$?
    [ "$rc" -eq 3 ] && continue
    [ "$rc" -ne 0 ] && return 2
    name="$(jq -r '.data.name // empty' <<<"$answer")"
    if ! jq -e --arg p "$LB_NAME_PATTERN" '.data.name // "" | test($p)' <<<"$answer" >/dev/null; then
      log "foreign target: VM $vm ($name) has the category of the set; remove the category from it"
      return 1
    fi
    KNOWN_VMS="$KNOWN_VMS$vm "
  done
}

deadline=$((SECONDS + TIMEOUT))
while :; do
  found="$(sessions "$LB_VPC" "$LB_CATEGORY")" || exit 2
  if [ "$(jq length <<<"$found")" -eq 0 ]; then
    log "no load balancer session in VPC $LB_VPC selects category $LB_CATEGORY"
    exit 1
  fi
  check_targets "$found"
  rc=$?
  [ "$rc" -ne 0 ] && exit "$rc"

  pending="$(jq -c --argjson want "$LB_NICS" --arg cat "$LB_CATEGORY" '
    [.[].targetsConfig.categoryTargets[]? | select([.matchAll[]?.extId] | index($cat))] as $targets
    | [$want[] | select(. as $n | any($targets[];
        ([.nics[]? | select(.virtualNicReference == $n and .health == "HEALTHY")] | length) == 0))]' <<<"$found")"
  if [ "$pending" = "[]" ]; then
    log "each new VM is HEALTHY in $(jq -r '[.[].name] | join(", ")' <<<"$found")"
    exit 0
  fi
  if [ "$SECONDS" -ge "$deadline" ]; then
    log "not HEALTHY after ${TIMEOUT}s: $pending"
    exit 1
  fi
  sleep "$POLL"
done
