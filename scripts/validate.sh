#!/usr/bin/env bash
set -euo pipefail

APP_URL="${APP_URL:-http://localhost:3000}"
PROM_URL="${PROM_URL:-http://localhost:9090}"
GRAFANA_URL="${GRAFANA_URL:-http://localhost:3001}"
ALERT_URL="${ALERT_URL:-http://localhost:9093}"
POSTGRES_EXPORTER_URL="${POSTGRES_EXPORTER_URL:-http://localhost:9187}"
REDIS_EXPORTER_URL="${REDIS_EXPORTER_URL:-http://localhost:9121}"
LOAD_SECONDS="${LOAD_SECONDS:-45}"

failures=0
PYTHON_BIN=""

if command -v python3 >/dev/null 2>&1; then
  PYTHON_BIN="python3"
elif command -v python >/dev/null 2>&1; then
  PYTHON_BIN="python"
fi

fail() {
  echo "FAIL - $*"
  failures=$((failures + 1))
}

ok() {
  echo "OK   - $*"
}

check_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    fail "missing required command: $1"
  fi
}

http_status() {
  curl -s -o /dev/null -w "%{http_code}" "$1"
}

expect_status() {
  local url="$1"
  local expected_csv="$2"
  local code
  code="$(http_status "$url")"
  if [[ ",${expected_csv}," == *",${code},"* ]]; then
    ok "${url} -> ${code}"
  else
    fail "${url} -> ${code} (expected ${expected_csv})"
  fi
}

check_cmd curl

echo "Checking endpoints..."
expect_status "${APP_URL}/" "200"
expect_status "${APP_URL}/metrics" "200"
expect_status "${PROM_URL}/-/ready" "200"
expect_status "${PROM_URL}/api/v1/targets" "200"
expect_status "${GRAFANA_URL}/login" "200,302"
expect_status "${ALERT_URL}/-/ready" "200"
expect_status "${POSTGRES_EXPORTER_URL}/metrics" "200"
expect_status "${REDIS_EXPORTER_URL}/metrics" "200"

echo "Validating app metrics exposure..."
metrics="$(curl -sf "${APP_URL}/metrics")"
if echo "${metrics}" | grep -q "http_server_requests_total"; then
  ok "http_server_requests_total exposed"
else
  fail "http_server_requests_total missing from /metrics"
fi
if echo "${metrics}" | grep -q "http_server_request_duration_seconds_bucket"; then
  ok "http_server_request_duration_seconds_bucket exposed"
else
  fail "http_server_request_duration_seconds_bucket missing from /metrics"
fi

echo "Validating error handling metrics..."
error_code="$(curl -s -o /dev/null -w "%{http_code}" "${APP_URL}/__validate_404")"
if [ "${error_code}" = "404" ]; then
  ok "404 response returned for /__validate_404"
else
  fail "expected 404 from /__validate_404, got ${error_code}"
fi
metrics="$(curl -sf "${APP_URL}/metrics")"
if echo "${metrics}" | grep -q 'http_server_requests_total{code="404".*path="/__validate_404"}'; then
  ok "404 counter recorded in /metrics"
else
  fail "404 counter missing for /__validate_404 in /metrics"
fi

echo "Checking Prometheus targets..."
targets_tmp="$(mktemp)"
if ! curl -sS --compressed -H "Accept: application/json" -o "${targets_tmp}" "${PROM_URL}/api/v1/targets"; then
  rm -f "${targets_tmp}"
  fail "Prometheus targets request failed"
elif [ ! -s "${targets_tmp}" ]; then
  echo "DEBUG - Prometheus targets returned empty body"
  echo "DEBUG - Response headers:"
  curl -sS -D - -o /dev/null "${PROM_URL}/api/v1/targets"
  rm -f "${targets_tmp}"
  fail "Prometheus targets response was empty"
else
if [ -n "${PYTHON_BIN}" ]; then
  "${PYTHON_BIN}" - "${targets_tmp}" <<'PY'
import json
import sys

path = sys.argv[1]
with open(path, "r") as fh:
    raw = fh.read()
    if not raw.strip():
        print("FAIL - Prometheus targets response was empty")
        sys.exit(1)
    data = json.loads(raw)
targets = data.get("data", {}).get("activeTargets", [])
jobs = ["rails_app", "postgres", "redis", "prometheus"]
missing = []
down = []

for job in jobs:
    matches = [t for t in targets if t.get("labels", {}).get("job") == job]
    if not matches:
        missing.append(job)
        continue
    if any(t.get("health") != "up" for t in matches):
        down.append(job)

if missing or down:
    if missing:
        print("FAIL - missing targets:", ", ".join(missing))
    if down:
        print("FAIL - targets not up:", ", ".join(down))
    sys.exit(1)

print("OK   - targets up: " + ", ".join(jobs))
PY
  if [ "$?" -ne 0 ]; then
    failures=$((failures + 1))
  fi
else
  if grep -q '"job":"rails_app"' "${targets_tmp}" && grep -q '"health":"up"' "${targets_tmp}"; then
    ok "targets look healthy (basic check)"
  else
    fail "targets missing or unhealthy (install python3 for detailed check)"
  fi
fi
rm -f "${targets_tmp}"
fi

echo "Generating load for ${LOAD_SECONDS}s to span multiple scrapes..."
end=$((SECONDS + LOAD_SECONDS))
while [ "${SECONDS}" -lt "${end}" ]; do
  curl -s "${APP_URL}/" >/dev/null
done

echo "Validating Prometheus rate and latency queries..."
increase_query='increase(http_server_requests_total{path="/",method="get"}[5m])'
increase_tmp="$(mktemp)"
if ! curl -sS -G --data-urlencode "query=${increase_query}" -o "${increase_tmp}" "${PROM_URL}/api/v1/query"; then
  rm -f "${increase_tmp}"
  fail "increase query request failed"
elif [ ! -s "${increase_tmp}" ]; then
  rm -f "${increase_tmp}"
  fail "increase query returned empty response"
elif [ -n "${PYTHON_BIN}" ]; then
  "${PYTHON_BIN}" - "${increase_tmp}" <<'PY'
import json
import sys

path = sys.argv[1]
with open(path, "r") as fh:
    data = json.load(fh)
result = data.get("data", {}).get("result", [])
if not result:
    print("FAIL - increase query returned no series")
    sys.exit(1)

value = float(result[0]["value"][1])
if value <= 0:
    print("FAIL - increase query returned non-positive value:", value)
    sys.exit(1)

print("OK   - increase query returned", value)
PY
  if [ "$?" -ne 0 ]; then
    failures=$((failures + 1))
  fi
else
  if grep -q '"result"\s*:\s*\[' "${increase_tmp}"; then
    ok "increase query returned data (basic check)"
  else
    fail "increase query returned no data (install python3 for detailed check)"
  fi
fi
rm -f "${increase_tmp}"

p95_query='histogram_quantile(0.95,sum(rate(http_server_request_duration_seconds_bucket{path="/"}[2m])) by (le))'
p95_tmp="$(mktemp)"
if ! curl -sS -G --data-urlencode "query=${p95_query}" -o "${p95_tmp}" "${PROM_URL}/api/v1/query"; then
  rm -f "${p95_tmp}"
  fail "p95 latency query request failed"
elif [ ! -s "${p95_tmp}" ]; then
  rm -f "${p95_tmp}"
  fail "p95 latency query returned empty response"
elif [ -n "${PYTHON_BIN}" ]; then
  "${PYTHON_BIN}" - "${p95_tmp}" <<'PY'
import json
import sys

path = sys.argv[1]
with open(path, "r") as fh:
    data = json.load(fh)
result = data.get("data", {}).get("result", [])
if not result:
    print("FAIL - p95 latency query returned no series")
    sys.exit(1)

value = float(result[0]["value"][1])
print("OK   - p95 latency seconds:", value)
PY
  if [ "$?" -ne 0 ]; then
    failures=$((failures + 1))
  fi
else
  if grep -q '"result"\s*:\s*\[' "${p95_tmp}"; then
    ok "p95 latency query returned data (basic check)"
  else
    fail "p95 latency query returned no data (install python3 for detailed check)"
  fi
fi
rm -f "${p95_tmp}"

if [ "${failures}" -eq 0 ]; then
  echo "All validations passed."
else
  echo "${failures} validation(s) failed."
  exit 1
fi
