#!/usr/bin/env bash
# The calls to the Prism Central v4 API that lb-wait.sh, drain.sh and the
# lb-session.sh of the module nutanix-flow-lb share.
# Define log before you source it, then call require for each variable that
# the script needs.
#
# Environment: NUTANIX_ENDPOINT, NUTANIX_PORT (9440), NUTANIX_USERNAME,
# NUTANIX_PASSWORD, NUTANIX_INSECURE (false), LB_BACKOFF (5),
# LB_TASK_POLL (3), LB_PAGE_LIMIT (100), LB_MAX_PAGES (50).

# shellcheck disable=SC2034 # the scripts that source this file use these paths
SESSIONS=/api/networking/v4.4/config/load-balancer-sessions
VMS=/api/vmm/v4.0/ahv/config/vms
TASKS=/api/prism/v4.0/config/tasks

BASE="https://${NUTANIX_ENDPOINT:-}:${NUTANIX_PORT:-9440}"
BACKOFF="${LB_BACKOFF:-5}" LIMIT="${LB_PAGE_LIMIT:-100}" MAX_PAGES="${LB_MAX_PAGES:-50}"
CURL_OPTS=(-sS -m 30 -H "Accept: application/json")
case "${NUTANIX_INSECURE:-false}" in true | True | TRUE | 1) CURL_OPTS+=(-k) ;; esac
HDR="$(mktemp)"
trap 'rm -f "$HDR"' EXIT

# require VAR...: exits 2 when a variable is empty.
require() {
  local v
  for v in "$@"; do
    if [ -z "${!v:-}" ]; then
      log "$v is not set"
      exit 2
    fi
  done
}

# curl reads \ and " inside the quotes of a config file line.
curl_user() {
  local u="${NUTANIX_USERNAME//\\/\\\\}" p="${NUTANIX_PASSWORD//\\/\\\\}"
  u="${u//\"/\\\"}" p="${p//\"/\\\"}"
  printf 'user = "%s:%s"\n' "$u" "$p"
}

# api METHOD PATH [BODY] [ETAG]: prints the body of a 2xx answer; the headers go
# to $HDR. Retries 429, 5xx and network errors with a longer pause each time.
# Returns 3 on 404 and 2 on any other code.
api() {
  local method="$1" path="$2" body="${3:-}" etag="${4:-}" answer code tries=0
  local args=("${CURL_OPTS[@]}" -X "$method" -D "$HDR" -w '\n%{http_code}')
  # Prism Central refuses a write without a request ID.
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
      404) return 3 ;;
      *)
        log "$method $path: $code $(printf '%s' "${answer%$'\n'*}" | head -c 300)"
        return 2
        ;;
    esac
  done
}

# etag: the ETag of the last answer.
etag() { awk -F': ' 'tolower($1)=="etag"{print $2}' "$HDR" | tr -d '\r'; }

# wait_task TASK: waits until a task ends. Returns 1 if it fails.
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
    sleep "${LB_TASK_POLL:-3}"
  done
  log "task $task did not finish"
  return 1
}

# list PATH [QUERY]: the items of each page of a list. A list longer than
# MAX_PAGES pages is an error, so that a wrong answer cannot loop forever.
list() {
  local path="$1" query="${2:-}" page=0 body all='[]' n
  while [ "$page" -lt "$MAX_PAGES" ]; do
    body="$(api GET "${path}?${query:+$query&}\$page=${page}&\$limit=${LIMIT}")" || return 2
    if ! all="$(jq -c --argjson acc "$all" '$acc + (.data // [])' <<<"$body" 2>/dev/null)"; then
      log "the list $path is not JSON: $(head -c 300 <<<"$body")"
      return 2
    fi
    n="$(jq '.data // [] | length' <<<"$body")"
    if [ "$n" -lt "$LIMIT" ]; then
      printf '%s' "$all"
      return 0
    fi
    page=$((page + 1))
  done
  log "the list $path has more than $MAX_PAGES pages"
  return 2
}

# sessions VPC CATEGORY: the sessions of the VPC that select the category.
sessions() {
  local all
  all="$(list "$SESSIONS")" || return 2
  jq -c --arg vpc "$1" --arg cat "$2" \
    '[.[] | select(.vpcReference == $vpc) | select([.targetsConfig.categoryTargets[]?.matchAll[]?.extId] | index($cat))]' <<<"$all"
}
