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
# Environment: LB_NAME, LB_SPEC, LB_POLL (3), LB_BACKOFF (5),
# NUTANIX_ENDPOINT, NUTANIX_PORT (9440), NUTANIX_USERNAME, NUTANIX_PASSWORD,
# NUTANIX_INSECURE (false).
# Exit: 0 done; 1 the task failed, or a session of another set has the name;
# 2 a missing variable or an API error.
set -uo pipefail

LIST=/api/networking/v4.4/config/load-balancer-sessions
TASKS=/api/prism/v4.0/config/tasks
POLL="${LB_POLL:-3}" BACKOFF="${LB_BACKOFF:-5}"
HDR="$(mktemp)"
trap 'rm -f "$HDR"' EXIT

log() { printf 'lb-session: %s\n' "$*" >&2; }

for v in LB_NAME LB_SPEC NUTANIX_ENDPOINT NUTANIX_USERNAME NUTANIX_PASSWORD; do
  if [ -z "${!v:-}" ]; then
    log "$v is not set"
    exit 2
  fi
done
BASE="https://${NUTANIX_ENDPOINT}:${NUTANIX_PORT:-9440}"
CURL_OPTS=(-sS -m 30 -H "Accept: application/json")
case "${NUTANIX_INSECURE:-false}" in true | True | TRUE | 1) CURL_OPTS+=(-k) ;; esac

# curl reads \ and " inside the quotes of a config file line.
curl_user() {
  local u="${NUTANIX_USERNAME//\\/\\\\}" p="${NUTANIX_PASSWORD//\\/\\\\}"
  u="${u//\"/\\\"}" p="${p//\"/\\\"}"
  printf 'user = "%s:%s"\n' "$u" "$p"
}

# api METHOD PATH [BODY] [ETAG]: prints the body of a 2xx answer; the headers go
# to $HDR. Retries 429, 5xx and network errors; any other code returns 2.
api() {
  local method="$1" path="$2" body="${3:-}" etag="${4:-}" answer code tries=0
  local args=("${CURL_OPTS[@]}" -X "$method" -D "$HDR" -w '\n%{http_code}')
  # Prism Central refuses a write without a request ID (NETWORKING-10007).
  [ "$method" != GET ] && args+=(-H "NTNX-Request-Id: $(uuidgen 2>/dev/null || cat /proc/sys/kernel/random/uuid)")
  [ -n "$etag" ] && args+=(-H "If-Match: $etag")
  [ -n "$body" ] && args+=(-H "Content-Type: application/json" --data "$body")
  while :; do
    # The credentials go through a config file, not the command line.
    answer="$(curl "${args[@]}" --config <(curl_user) "${BASE}${path}" 2>/dev/null)" || answer=$'\n000'
    code="${answer##*$'\n'}"
    case "$code" in
      2??)
        printf '%s' "${answer%$'\n'*}"
        return 0
        ;;
      429 | 5?? | 000)
        tries=$((tries + 1))
        if [ "$tries" -ge 5 ]; then
          log "$method $path: $code after $tries tries"
          return 2
        fi
        sleep $((tries * BACKOFF))
        ;;
      *)
        log "$method $path: $code $(printf '%s' "${answer%$'\n'*}" | head -c 500)"
        return 2
        ;;
    esac
  done
}

find_session() { api GET "${LIST}?\$filter=name%20eq%20%27${LB_NAME}%27" | jq -c '.data[0] // empty'; }

wait_task() {
  local task="$1" answer status
  for _ in $(seq 1 120); do
    answer="$(api GET "${TASKS}/${task}")" || return 2
    status="$(jq -r '.data.status // empty' <<<"$answer")"
    case "$status" in
      SUCCEEDED) return 0 ;;
      FAILED | CANCELED)
        log "task $task $status: $(jq -c '[.data.errorMessages[]?.message]' <<<"$answer")"
        return 1
        ;;
    esac
    sleep "$POLL"
  done
  log "task $task did not finish"
  return 1
}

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
  local id="$1" etag answer task
  api GET "${LIST}/${id}" >/dev/null || return 2
  etag="$(awk -F': ' 'tolower($1)=="etag"{print $2}' "$HDR" | tr -d '\r')"
  answer="$(api DELETE "${LIST}/${id}" "" "$etag")" || return 2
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
  answer="$(api POST "$LIST" "$LB_SPEC")" || return 2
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
