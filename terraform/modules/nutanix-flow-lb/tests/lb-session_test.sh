#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034 # check evaluates the conditions later
# Tests of scripts/lb-session.sh against a fake curl that records each call and
# answers from a scenario. Usage: bash tests/lb-session_test.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../scripts/lb-session.sh"
FAILED=0
DIRS=()

SPEC='{"name":"edge-test","description":"test","type":"NETWORK_LOAD_BALANCER","vpcReference":"vpc1","algorithm":"FIVE_TUPLE_HASH","listener":{"protocol":"TCP","portRanges":[{"startPort":443,"endPort":443},{"startPort":80,"endPort":80}],"virtualIP":{"subnetReference":"sn1","assignmentType":"STATIC","ipAddress":{"ipv4":{"value":"192.0.2.20"}}}},"targetsConfig":{"categoryTargets":[{"matchAll":[{"scope":"VM","extId":"cat1"}],"port":443},{"matchAll":[{"scope":"VM","extId":"cat1"}],"port":80}]},"healthCheckConfig":{"intervalSecs":5,"timeoutSecs":2,"successThreshold":3,"failureThreshold":3}}'
EXISTING='{"data":[{"extId":"lb1","name":"edge-test","vpcReference":"vpc1","algorithm":"FIVE_TUPLE_HASH","listener":{"protocol":"TCP","portRanges":[{"startPort":443,"endPort":443},{"startPort":80,"endPort":80}],"virtualIP":{"ipAddress":{"ipv4":{"value":"192.0.2.20","prefixLength":32}}}},"targetsConfig":{"categoryTargets":[{"matchAll":[{"scope":"VM","extId":"cat1"}],"port":443},{"matchAll":[{"scope":"VM","extId":"cat1"}],"port":80}]},"healthCheckConfig":{"intervalSecs":5,"timeoutSecs":2,"successThreshold":3,"failureThreshold":3}}]}'

setup() {
  FAKE_DIR="$(mktemp -d)"
  DIRS+=("$FAKE_DIR")
  export FAKE_DIR
  mkdir -p "$FAKE_DIR/bin"
  # The Nix build sandbox has no /usr/bin/env.
  printf '#!%s\n' "$BASH" >"$FAKE_DIR/bin/curl"
  cat >>"$FAKE_DIR/bin/curl" <<'FAKE'
method=GET url="" body="" write="" hdrfile="" config=""
headers=()
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method="$2"; shift 2 ;;
    -H) headers+=("$2"); shift 2 ;;
    --data) body="$2"; shift 2 ;;
    -w) write="$2"; shift 2 ;;
    -D) hdrfile="$2"; shift 2 ;;
    --config) config="$(cat "$2")"; shift 2 ;;
    -m) shift 2 ;;
    https://*) url="$1"; shift ;;
    *) shift ;;
  esac
done
jq -cn --arg m "$method" --arg u "$url" --arg b "$body" --arg c "$config" \
  --argjson h "$(printf '%s\n' "${headers[@]}" | jq -R . | jq -s .)" \
  '{method:$m, url:$u, body:$b, config:$c, headers:$h}' >>"$FAKE_DIR/calls.jsonl"
# shellcheck disable=SC1091
. "$FAKE_DIR/scenario.sh"
CODE=200 BODY='{}' ETAG=""
respond "$method" "$url"
[ -n "$hdrfile" ] && printf 'etag: %s\r\n' "$ETAG" >"$hdrfile"
printf '%s' "$BODY"
[ -n "$write" ] && printf '\n%s' "$CODE"
exit 0
FAKE
  chmod +x "$FAKE_DIR/bin/curl"
  export PATH="$FAKE_DIR/bin:$PATH"
  export NUTANIX_ENDPOINT=pc.test NUTANIX_USERNAME=runner NUTANIX_PASSWORD=s3cret NUTANIX_INSECURE=true
  export LB_NAME=edge-test LB_SPEC="$SPEC" LB_TASK_POLL=0 LB_BACKOFF=0
}

calls() { jq -c "select($1)" "$FAKE_DIR/calls.jsonl" 2>/dev/null; }
count() { calls "$1" | wc -l | tr -d ' '; }
check() {
  local name="$1" condition="$2"
  if eval "$condition"; then echo "PASS $name"; else echo "FAIL $name: $condition"; sed 's/^/    /' "$FAKE_DIR/out" 2>/dev/null; FAILED=1; fi
}
run_script() { bash "$SCRIPT" "$1" >"$FAKE_DIR/out" 2>&1; echo $?; }

# ---------------------------------------------------------------------------
test_create_when_missing() {
  setup
  cat >"$FAKE_DIR/scenario.sh" <<EOF
respond() {
  case "\$1 \$2" in
    "GET "*"load-balancer-sessions?"*) if [ -f "$FAKE_DIR/created" ]; then BODY='$EXISTING'; else BODY='{"data":[]}'; fi ;;
    "POST "*"load-balancer-sessions") touch "$FAKE_DIR/created"; CODE=202; BODY='{"data":{"extId":"task1"}}' ;;
    "GET "*"/tasks/task1") BODY='{"data":{"status":"SUCCEEDED"}}' ;;
  esac
}
EOF
  local rc; rc=$(run_script create)
  check create_exit_zero '[ "$rc" = 0 ]'
  check create_one_post '[ "$(count '"'"'.method == "POST"'"'"')" = 1 ]'
  check create_body_is_the_spec '[ "$(calls '"'"'.method == "POST"'"'"' | jq -c ".body | fromjson | .targetsConfig.categoryTargets[0].matchAll[0].extId")" = "\"cat1\"" ]'
  check create_request_id '[ -n "$(calls '"'"'.method == "POST" and (.headers | any(startswith("NTNX-Request-Id: ")))'"'"')" ]'
  check create_password_not_in_argv '[ -z "$(calls '"'"'(.url + .body) | contains("s3cret")'"'"')" ]'
}

test_password_escaped() {
  setup
  cat >"$FAKE_DIR/scenario.sh" <<EOF
respond() { case "\$1 \$2" in "GET "*"load-balancer-sessions?"*) BODY='{"data":[]}' ;; esac; }
EOF
  export NUTANIX_PASSWORD='pa\ss"word'
  run_script delete >/dev/null
  check password_escaped_in_config '[ "$(calls '"'"'.config != ""'"'"' | head -1 | jq -r .config)" = '"'"'user = "runner:pa\\ss\"word"'"'"' ]'
}

test_create_adopts_same_session() {
  setup
  cat >"$FAKE_DIR/scenario.sh" <<EOF
respond() { case "\$1 \$2" in "GET "*"load-balancer-sessions?"*) BODY='$EXISTING' ;; esac; }
EOF
  local rc; rc=$(run_script create)
  check adopt_exit_zero '[ "$rc" = 0 ]'
  check adopt_no_post '[ "$(count '"'"'.method == "POST"'"'"')" = 0 ]'
}

test_create_adopts_when_api_orders_ports_differently() {
  setup
  local reordered
  reordered=$(jq -c '.data[0].listener.portRanges |= reverse | .data[0].targetsConfig.categoryTargets |= reverse' <<<"$EXISTING")
  cat >"$FAKE_DIR/scenario.sh" <<EOF
respond() { case "\$1 \$2" in "GET "*"load-balancer-sessions?"*) BODY='$reordered' ;; esac; }
EOF
  local rc; rc=$(run_script create)
  check reorder_exit_zero '[ "$rc" = 0 ]'
  check reorder_no_write '[ "$(count '"'"'.method != "GET"'"'"')" = 0 ]'
}

test_create_replaces_other_protocol() {
  setup
  local other; other=$(jq -c '.data[0].listener.protocol = "UDP"' <<<"$EXISTING")
  cat >"$FAKE_DIR/scenario.sh" <<EOF
respond() {
  case "\$1 \$2" in
    "GET "*"load-balancer-sessions?"*) if [ -f "$FAKE_DIR/deleted" ]; then BODY='{"data":[]}'; [ -f "$FAKE_DIR/created" ] && BODY='$EXISTING'; else BODY='$other'; fi ;;
    "GET "*"load-balancer-sessions/lb1") ETAG=e3; BODY='{"data":{"extId":"lb1"}}' ;;
    "DELETE "*"load-balancer-sessions/lb1") touch "$FAKE_DIR/deleted"; CODE=202; BODY='{"data":{"extId":"task-del"}}' ;;
    "POST "*) touch "$FAKE_DIR/created"; CODE=202; BODY='{"data":{"extId":"task-new"}}' ;;
    "GET "*"/tasks/"*) BODY='{"data":{"status":"SUCCEEDED"}}' ;;
  esac
}
EOF
  local rc; rc=$(run_script create)
  check protocol_change_exit_zero '[ "$rc" = 0 ]'
  check protocol_change_replaces '[ "$(jq -r "select(.method != \"GET\") | .method" "$FAKE_DIR/calls.jsonl" | tr "\n" " ")" = "DELETE POST " ]'
}

test_create_replaces_other_session() {
  setup
  local other; other=$(jq -c '.data[0].healthCheckConfig.failureThreshold = 1' <<<"$EXISTING")
  cat >"$FAKE_DIR/scenario.sh" <<EOF
respond() {
  case "\$1 \$2" in
    "GET "*"load-balancer-sessions?"*) if [ -f "$FAKE_DIR/deleted" ]; then BODY='{"data":[]}'; [ -f "$FAKE_DIR/created" ] && BODY='$EXISTING'; else BODY='$other'; fi ;;
    "GET "*"load-balancer-sessions/lb1") ETAG=e3; BODY='{"data":{"extId":"lb1"}}' ;;
    "DELETE "*"load-balancer-sessions/lb1") touch "$FAKE_DIR/deleted"; CODE=202; BODY='{"data":{"extId":"task-del"}}' ;;
    "POST "*) touch "$FAKE_DIR/created"; CODE=202; BODY='{"data":{"extId":"task-new"}}' ;;
    "GET "*"/tasks/"*) BODY='{"data":{"status":"SUCCEEDED"}}' ;;
  esac
}
EOF
  local rc; rc=$(run_script create)
  check replace_exit_zero '[ "$rc" = 0 ]'
  check replace_deletes_then_posts '[ "$(jq -r "select(.method != \"GET\") | .method" "$FAKE_DIR/calls.jsonl" | tr "\n" " ")" = "DELETE POST " ]'
  check replace_says_why '[ -n "$(grep -i "differ" "$FAKE_DIR/out")" ]'
}

test_create_keeps_session_of_another_set() {
  setup
  local other; other=$(jq -c '.data[0].targetsConfig.categoryTargets[].matchAll[0].extId = "cat2"' <<<"$EXISTING")
  cat >"$FAKE_DIR/scenario.sh" <<EOF
respond() { case "\$1 \$2" in "GET "*"load-balancer-sessions?"*) BODY='$other' ;; esac; }
EOF
  local rc; rc=$(run_script create)
  check other_set_exit_one '[ "$rc" = 1 ]'
  check other_set_no_write '[ "$(count '"'"'.method != "GET"'"'"')" = 0 ]'
  check other_set_says_why '[ -n "$(grep "does not select the category cat1" "$FAKE_DIR/out")" ]'
}

test_create_refused_by_api() {
  setup
  cat >"$FAKE_DIR/scenario.sh" <<EOF
respond() {
  case "\$1 \$2" in
    "GET "*"load-balancer-sessions?"*) BODY='{"data":[]}' ;;
    "POST "*) CODE=400; BODY='{"data":{"error":{"validationErrorMessages":[{"message":"missing description"}]}}}' ;;
  esac
}
EOF
  local rc; rc=$(run_script create)
  check refused_exit_two '[ "$rc" = 2 ]'
  check refused_shows_the_error '[ -n "$(grep "missing description" "$FAKE_DIR/out")" ]'
}

test_create_task_failed() {
  setup
  cat >"$FAKE_DIR/scenario.sh" <<EOF
respond() {
  case "\$1 \$2" in
    "GET "*"load-balancer-sessions?"*) BODY='{"data":[]}' ;;
    "POST "*) CODE=202; BODY='{"data":{"extId":"task1"}}' ;;
    "GET "*"/tasks/task1") BODY='{"data":{"status":"FAILED","errorMessages":[{"message":"vip in use"}]}}' ;;
  esac
}
EOF
  local rc; rc=$(run_script create)
  check task_failed_exit_one '[ "$rc" = 1 ]'
  check task_failed_shows_the_error '[ -n "$(grep "vip in use" "$FAKE_DIR/out")" ]'
}

test_delete_existing() {
  setup
  cat >"$FAKE_DIR/scenario.sh" <<EOF
respond() {
  case "\$1 \$2" in
    "GET "*"load-balancer-sessions?"*) BODY='$EXISTING' ;;
    "GET "*"load-balancer-sessions/lb1") ETAG=e7; BODY='{"data":{"extId":"lb1"}}' ;;
    "DELETE "*"load-balancer-sessions/lb1") CODE=202; BODY='{"data":{"extId":"task2"}}' ;;
    "GET "*"/tasks/task2") BODY='{"data":{"status":"SUCCEEDED"}}' ;;
  esac
}
EOF
  local rc; rc=$(run_script delete)
  check delete_exit_zero '[ "$rc" = 0 ]'
  check delete_headers '[ -n "$(calls '"'"'.method == "DELETE" and (.headers | any(. == "If-Match: e7")) and (.headers | any(startswith("NTNX-Request-Id: ")))'"'"')" ]'
}

test_delete_leaves_another_session() {
  setup
  local other; other=$(jq -c '.data[0].healthCheckConfig.failureThreshold = 1' <<<"$EXISTING")
  cat >"$FAKE_DIR/scenario.sh" <<EOF
respond() { case "\$1 \$2" in "GET "*"load-balancer-sessions?"*) BODY='$other' ;; esac; }
EOF
  local rc; rc=$(run_script delete)
  check delete_other_exit_zero '[ "$rc" = 0 ]'
  check delete_other_no_delete '[ "$(count '"'"'.method == "DELETE"'"'"')" = 0 ]'
}

test_delete_missing() {
  setup
  cat >"$FAKE_DIR/scenario.sh" <<EOF
respond() { case "\$1 \$2" in "GET "*"load-balancer-sessions?"*) BODY='{"data":[]}' ;; esac; }
EOF
  local rc; rc=$(run_script delete)
  check delete_missing_exit_zero '[ "$rc" = 0 ]'
  check delete_missing_no_delete '[ "$(count '"'"'.method == "DELETE"'"'"')" = 0 ]'
}

test_delete_api_error() {
  setup
  cat >"$FAKE_DIR/scenario.sh" <<EOF
respond() { CODE=403; BODY='{"data":{"error":[{"message":"forbidden"}]}}'; }
EOF
  local rc; rc=$(run_script delete)
  check delete_error_exit_two '[ "$rc" = 2 ]'
}

test_usage() {
  setup
  unset LB_SPEC
  local rc; rc=$(run_script create)
  check usage_exit_two '[ "$rc" = 2 ]'
}

test_create_when_missing
test_password_escaped
test_create_adopts_same_session
test_create_adopts_when_api_orders_ports_differently
test_create_replaces_other_protocol
test_create_replaces_other_session
test_create_keeps_session_of_another_set
test_create_refused_by_api
test_create_task_failed
test_delete_existing
test_delete_leaves_another_session
test_delete_missing
test_delete_api_error
test_usage

rm -rf "${DIRS[@]}"
if [ "$FAILED" = 0 ]; then echo "ALL PASS"; else echo "SOME FAILED"; exit 1; fi
