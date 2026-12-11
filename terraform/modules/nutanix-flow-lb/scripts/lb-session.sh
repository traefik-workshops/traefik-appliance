#!/usr/bin/env bash
# Creates or deletes the Flow load balancer session. The nutanix provider has no
# resource for it.
#
#   lb-session.sh create   POST LB_SPEC; adopt a session with the same name and
#                          spec; delete and recreate one whose spec differs
#                          and that selects the category of LB_SPEC
#   lb-session.sh delete   delete the session named LB_NAME if its spec is still
#                          LB_SPEC (a replacement can have made a new one)
#
# Environment: LB_NAME, LB_SPEC, and the variables of pc-api.sh in the module
# nutanix-appliance.
# Exit: 0 done; 1 the task failed, or a session of another set has the name;
# 2 a missing variable or an API error.
set -uo pipefail

log() { printf 'lb-session: %s\n' "$*" >&2; }

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source-path=SCRIPTDIR source=../../nutanix-appliance/scripts/pc-api.sh
. "$HERE/../../nutanix-appliance/scripts/pc-api.sh"
require LB_NAME LB_SPEC NUTANIX_ENDPOINT NUTANIX_USERNAME NUTANIX_PASSWORD

find_session() { api GET "${SESSIONS}?\$filter=name%20eq%20%27${LB_NAME}%27" | jq -c '.data[0] // empty'; }

# The fields of a session that must be equal to the fields of LB_SPEC. The API
# can give the ports and the targets in another order.
identity() {
  jq -c '{vpc: .vpcReference, algorithm, protocol: .listener.protocol,
    vip: .listener.virtualIP.ipAddress.ipv4.value,
    ports: ([.listener.portRanges[]? | [.startPort, .endPort]] | sort),
    targets: ([.targetsConfig.categoryTargets[]? | {categories: ([.matchAll[]?.extId] | sort), port}] | sort),
    health: (.healthCheckConfig | {intervalSecs, timeoutSecs, successThreshold, failureThreshold})}'
}

# delete_session ID: deletes one session and waits for its task.
delete_session() {
  local id="$1" answer task
  api GET "${SESSIONS}/${id}" >/dev/null || return 2
  answer="$(api DELETE "${SESSIONS}/${id}" "" "$(etag)")" || return 2
  task="$(jq -r '.data.extId // empty' <<<"$answer")"
  [ -n "$task" ] || { log "no task in the answer: $(head -c 300 <<<"$answer")"; return 2; }
  wait_task "$task"
}

create() {
  local existing answer task category
  existing="$(find_session)" || return 2
  if [ -n "$existing" ]; then
    if [ "$(identity <<<"$existing")" = "$(identity <<<"$LB_SPEC")" ]; then
      log "session $LB_NAME exists with the same spec: adopted"
      return 0
    fi
    # Another set can use the same name: delete only a session that selects this set.
    category="$(jq -r '.targetsConfig.categoryTargets[0].matchAll[0].extId' <<<"$LB_SPEC")"
    if ! jq -e --arg cat "$category" '[.targetsConfig.categoryTargets[]?.matchAll[]?.extId] | index($cat)' <<<"$existing" >/dev/null; then
      log "session $LB_NAME exists and does not select the category $category of this set: give the set another name"
      return 1
    fi
    log "session $LB_NAME exists and its spec differs: replace it (the VIP is down meanwhile)"
    delete_session "$(jq -r '.extId' <<<"$existing")" || return $?
  fi
  log "create $LB_NAME"
  answer="$(api POST "$SESSIONS" "$LB_SPEC")" || return 2
  task="$(jq -r '.data.extId // empty' <<<"$answer")"
  [ -n "$task" ] || { log "no task in the answer: $(head -c 300 <<<"$answer")"; return 2; }
  wait_task "$task" || return $?
  existing="$(find_session)" || return 2
  [ -n "$existing" ] || { log "the task succeeded but no session $LB_NAME exists"; return 1; }
}

delete() {
  local existing
  existing="$(find_session)" || return 2
  if [ -z "$existing" ]; then
    log "no session $LB_NAME"
    return 0
  fi
  if [ "$(identity <<<"$existing")" != "$(identity <<<"$LB_SPEC")" ]; then
    log "session $LB_NAME has another spec (a replacement made it): left in place"
    return 0
  fi
  log "delete $LB_NAME"
  delete_session "$(jq -r '.extId' <<<"$existing")"
}

case "${1:-}" in
  create) create ;;
  delete) delete ;;
  *)
    echo "usage: $0 create|delete" >&2
    exit 2
    ;;
esac
