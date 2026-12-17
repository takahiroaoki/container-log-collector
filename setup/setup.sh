#!/usr/bin/env bash
# One-shot Elasticsearch setup. Idempotent: safe to run on every `docker compose up`.
#   1. Wait for Elasticsearch
#   2. Set the kibana_system password
#   3. Register the ILM policy and the index template
#   4. Apply the policy to indices that already exist
# Run as: bash /setup/setup.sh (no executable bit needed).
set -euo pipefail

ES_URL="http://elasticsearch:9200"
SETUP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${ELASTIC_PASSWORD:?ELASTIC_PASSWORD is required}"
: "${KIBANA_PASSWORD:?KIBANA_PASSWORD is required}"

RESPONSE_FILE="$(mktemp)"
trap 'rm -f "$RESPONSE_FILE"' EXIT

# api METHOD PATH [extra curl args...]
# Calls Elasticsearch as `elastic`; returns non-zero unless the HTTP status is 2xx.
api() {
  local method="$1" path="$2" code
  shift 2
  code="$(curl -s -o "$RESPONSE_FILE" -w '%{http_code}' \
    -u "elastic:${ELASTIC_PASSWORD}" -X "$method" \
    -H 'Content-Type: application/json' "$@" "${ES_URL}${path}")" || code=000
  if [[ "$code" != 2* ]]; then
    echo "ERROR: ${method} ${path} -> HTTP ${code}" >&2
    cat "$RESPONSE_FILE" >&2 || true
    echo >&2
    return 1
  fi
  echo "OK: ${method} ${path} -> HTTP ${code}"
}

echo "Waiting for Elasticsearch..."
for i in $(seq 1 30); do
  code="$(curl -s -o /dev/null -w '%{http_code}' -u "elastic:${ELASTIC_PASSWORD}" \
    "${ES_URL}/_cluster/health?wait_for_status=yellow&timeout=5s")" || code=000
  if [[ "$code" == "200" ]]; then
    break
  fi
  if [[ "$i" == 30 ]]; then
    echo "ERROR: Elasticsearch not reachable (last HTTP ${code})" >&2
    exit 1
  fi
  echo "attempt ${i}: HTTP ${code}, retrying in 5s"
  sleep 5
done

# JSON-escape the password (backslash and double quote) and send it via stdin
# so it does not appear in the process arguments.
escaped_pw="${KIBANA_PASSWORD//\\/\\\\}"
escaped_pw="${escaped_pw//\"/\\\"}"
printf '{"password":"%s"}' "$escaped_pw" |
  api POST /_security/user/kibana_system/_password --data-binary @-

api PUT /_ilm/policy/docker-logs --data-binary "@${SETUP_DIR}/ilm-policy.json"
api PUT /_index_template/docker-logs --data-binary "@${SETUP_DIR}/index-template.json"

# Indices created before the template existed: attach the policy and drop replicas.
# Wildcard requests with no matching index succeed (allow_no_indices=true).
api PUT '/docker-logs-*/_settings?allow_no_indices=true' \
  --data-binary '{"index.lifecycle.name":"docker-logs","index.number_of_replicas":0}'

echo "Setup complete."
