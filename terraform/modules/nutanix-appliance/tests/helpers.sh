#!/usr/bin/env bash
# shellcheck disable=SC2034 # the test files use these variables
# Test helpers for the scripts: a fake curl that records each call in
# $FAKE_DIR/calls.jsonl and answers from the function respond in
# $FAKE_DIR/scenario.sh. respond gets the method and the URL, and sets CODE,
# BODY and ETAG.

FAILED=0
DIRS=()

setup() {
  FAKE_DIR="$(mktemp -d)"
  DIRS+=("$FAKE_DIR")
  export FAKE_DIR
  mkdir -p "$FAKE_DIR/bin"
  # The Nix build sandbox has no /usr/bin/env.
  printf '#!%s\n' "$BASH" >"$FAKE_DIR/bin/curl"
  cat >>"$FAKE_DIR/bin/curl" <<'FAKE'
method=GET url="" body="" write="" hdrfile="" config="" insecure=false
headers=()
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method="$2"; shift 2 ;;
    -H) headers+=("$2"); shift 2 ;;
    --data) body="$2"; shift 2 ;;
    -w) write="$2"; shift 2 ;;
    -D) hdrfile="$2"; shift 2 ;;
    --config) config="$(cat "$2")"; shift 2 ;;
    -k) insecure=true; shift ;;
    -m) shift 2 ;;
    https://*) url="$1"; shift ;;
    *) shift ;;
  esac
done
jq -cn --arg m "$method" --arg u "$url" --arg b "$body" --arg c "$config" --argjson k "$insecure" \
  --argjson h "$(printf '%s\n' "${headers[@]}" | jq -R . | jq -s .)" \
  '{method:$m, url:$u, body:$b, config:$c, insecure:$k, headers:$h}' >>"$FAKE_DIR/calls.jsonl"
# A counter in a file, because each call is a new process.
next() {
  local n
  n=$(($(cat "$FAKE_DIR/n.$1" 2>/dev/null || echo 0) + 1))
  echo "$n" >"$FAKE_DIR/n.$1"
  echo "$n"
}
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
  export NUTANIX_ENDPOINT=pc.test NUTANIX_PORT=9440 NUTANIX_USERNAME=runner NUTANIX_PASSWORD=s3cret NUTANIX_INSECURE=true
}

calls() { jq -c "select($1)" "$FAKE_DIR/calls.jsonl" 2>/dev/null; }
count() { calls "$1" | wc -l | tr -d ' '; }

check() {
  local name="$1" condition="$2"
  if eval "$condition"; then
    echo "PASS $name"
  else
    echo "FAIL $name: $condition"
    sed 's/^/    /' "$FAKE_DIR/out" 2>/dev/null
    FAILED=1
  fi
}

finish() {
  rm -rf "${DIRS[@]}"
  if [ "$FAILED" = 0 ]; then echo "ALL PASS"; else echo "SOME FAILED"; exit 1; fi
}
