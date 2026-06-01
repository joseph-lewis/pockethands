#!/usr/bin/env bash
# fake_curl.sh — a `curl` test double for ralph_runner_openhands.sh unit tests.
#
# The runner invokes curl through ${RALPH_OH_CURL_BIN:-curl}; tests point that
# at this script. It replays fixtures from $STUB_DIR and honors the runner's
# `-w '\n%{http_code}'` by emitting  <body>\n<status>  (no trailing newline,
# exactly like real curl).
#
# Per-call it appends  METHOD|CATEGORY|URL  to $STUB_DIR/calls.log so tests can
# assert which endpoint was hit and what query string was sent.
#
# Fixtures (all optional; sensible defaults):
#   $STUB_DIR/create.json     body for POST /app-conversations
#   $STUB_DIR/send.json       body for POST .../send-message
#   $STUB_DIR/events.json     body for every GET .../events/search
#   $STUB_DIR/events.N.json   body for the N-th events poll (overrides events.json)
#   $STUB_DIR/<cat>.status    HTTP status to return for that category (default 200)
#
# Per-call it also records the last request body (the `-d` payload) for each
# category to $STUB_DIR/<cat>.body.json so tests can assert what was POSTed
# (e.g. the llm_model in a create payload). Categories with no body are skipped.
set -uo pipefail

STUB_DIR="${STUB_DIR:?STUB_DIR must be set for fake_curl.sh}"

method="GET"
url=""
data=""
prev=""
for a in "$@"; do
  if [[ "$prev" == "-X" ]]; then method="$a"; fi
  if [[ "$prev" == "-d" ]]; then data="$a"; fi
  case "$a" in
    http://*|https://*) url="$a" ;;
  esac
  prev="$a"
done

# Categorize the endpoint. Order matters: /send-message and /events/search both
# contain "app-conversations", so test them first.
cat="other"
case "$url" in
  *"/send-message"*)    cat="send" ;;
  *"/events/search"*)   cat="events" ;;
  *"/app-conversations"*) cat="create" ;;
esac

printf '%s|%s|%s\n' "$method" "$cat" "$url" >> "$STUB_DIR/calls.log"

# Record the request body (last write wins per category) for body assertions.
if [[ -n "$data" ]]; then
  printf '%s' "$data" > "$STUB_DIR/$cat.body.json"
fi

# Status.
status=200
if [[ -f "$STUB_DIR/$cat.status" ]]; then
  status="$(cat "$STUB_DIR/$cat.status")"
fi

# Body.
body=""
if [[ "$cat" == "events" ]]; then
  n=$(( $(cat "$STUB_DIR/events.count" 2>/dev/null || echo 0) + 1 ))
  echo "$n" > "$STUB_DIR/events.count"
  if   [[ -f "$STUB_DIR/events.$n.json" ]]; then body="$(cat "$STUB_DIR/events.$n.json")"
  elif [[ -f "$STUB_DIR/events.json"    ]]; then body="$(cat "$STUB_DIR/events.json")"
  else body='{"events":[]}'
  fi
else
  if [[ -f "$STUB_DIR/$cat.json" ]]; then body="$(cat "$STUB_DIR/$cat.json")"
  else body='{}'
  fi
fi

printf '%s\n%s' "$body" "$status"
exit 0
