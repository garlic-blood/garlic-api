#!/usr/bin/env bash
# Measures garlic.cache on the to-do example: the same requests with caching on, as the example
# ships, and off. Builds two copies of the example in a scratch copy of the workspace, both with
# the rate limits raised so a load test isn't refused. The uncached copy drops the output cache
# and lets the HybridCache store nothing. Each server fills its store to the example's 100,000
# to-do cap (1,000 for each of 100 callers), then oha loads one caller's requests. Prints a
# Markdown table. Needs blood, oha, node and taskset on PATH.
#
#     bench/cache.sh                       # 10 s per run, 64 connections
#     SECONDS_PER_RUN=30 CONNECTIONS=256 bench/cache.sh
#     SERVER_CPUS=0,1 LOAD_CPUS=2,3 bench/cache.sh
set -euo pipefail
cd "$(dirname "$0")/.."
duration="${SECONDS_PER_RUN:-10}s"
conns="${CONNECTIONS:-64}"
server_cpus="${SERVER_CPUS:-0,1}"
load_cpus="${LOAD_CPUS:-2,3}"
work="$(mktemp -d)"
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$work"' EXIT
export TODO_API_JWT_SECRET="bench-secret-that-is-at-least-32-bytes-long"

# patch FILE PERL_SUBSTITUTION: applies it and fails unless it changed the file.
patch() {
  local before; before=$(md5sum "$1")
  perl -0pi -e "$2" "$1"
  [ "$before" != "$(md5sum "$1")" ] || { echo "bench/cache.sh: '$2' didn't apply to $1" >&2; exit 1; }
}

copy() {
  mkdir -p "$work/$1"
  tar --exclude=./.git --exclude=./.amp -cf - . | tar -xf - -C "$work/$1"
  # 100 requests a minute per client and 20 writes per caller would refuse a load test at once.
  patch "$work/$1/examples/todo_api/api.blood" 's/permits: 100, window_ms: 60_000/permits: 1_000_000_000, window_ms: 1_000/'
  patch "$work/$1/examples/todo_api/api.blood" 's/permits: 20, window_ms: 60_000/permits: 1_000_000_000, window_ms: 1_000/'
}

copy cached
copy uncached
patch "$work/uncached/examples/todo_api/main.blood" 's/\n\s*garlic\.cache\.OutputCache\(contract, output_cache\(\)\),//'
patch "$work/uncached/examples/todo_api/api.blood" 's/garlic\.cache\.HybridCacheOptions \{\} \}/garlic.cache.HybridCacheOptions { max_value_bytes: 0 } }/'
for v in cached uncached; do
  (cd "$work/$v" && blood --db "$work/$v.db" build todo_api.server.main -o "$work/$v.bin" >/dev/null)
done

# load PORT TOKEN PATH [EXTRA_HEADER] -> "requests/s p50_ms p99_ms statuses"
load() {
  local extra=()
  [ -n "${4:-}" ] && extra=(-H "$4")
  taskset -c "$load_cpus" oha -z "$duration" -c "$conns" --no-tui --output-format json \
    -H "Authorization: Bearer $2" "${extra[@]}" "http://127.0.0.1:$1$3" > "$work/oha.json"
  node -e '
    const r = require(process.argv[1]);
    const codes = Object.entries(r.statusCodeDistribution).map(([c, n]) => `${c}×${n}`).join(" ");
    if (r.summary.successRate < 1) throw new Error("some requests failed: " + codes);
    const ms = (s) => (s * 1000).toFixed(2);
    console.log(Math.round(r.summary.requestsPerSec), ms(r.latencyPercentiles.p50), ms(r.latencyPercentiles.p99), codes);
  ' "$work/oha.json"
}

# fill PORT: 1,000 to-dos for each of 100 callers, the example's cap. ada comes last, so her
# to-dos, 99,001 to 100,000, sit at the end of the store's scan.
fill() {
  for i in $(seq 0 99); do
    local subject="user$i"; [ "$i" = 99 ] && subject=ada
    local token; token=$("$bin" token "$subject" --scope todos:write)
    taskset -c "$load_cpus" oha -n 1000 -c 32 --no-tui --output-format json -m POST \
      -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
      -d "{\"title\":\"to-do of $subject\",\"tags\":[\"bench\"]}" "http://127.0.0.1:$1/api/todos" > "$work/fill.json"
    node -e 'const r = require(process.argv[1]); if ((r.statusCodeDistribution["201"] || 0) !== 1000) throw new Error(JSON.stringify(r.statusCodeDistribution))' "$work/fill.json"
  done
}

echo "| Request | Caching | req/s ($conns conn) | p50 ms | p99 ms | Statuses |"
echo "|---|---|---:|---:|---:|---|"
port=8301
for v in cached uncached; do
  bin="$work/$v.bin"
  taskset -c "$server_cpus" "$bin" serve "$port" >/dev/null 2>&1 &
  pid=$!
  until curl -s -o /dev/null "http://127.0.0.1:$port/api/health"; do sleep 0.05; done
  fill "$port"
  ada=$("$bin" token ada --scope todos:write)
  etag=$(curl -s -D - -o /dev/null -H "Authorization: Bearer $ada" "http://127.0.0.1:$port/api/todos" | tr -d '\r' | awk -F': ' 'tolower($1) == "etag" { print $2 }')
  label=$([ "$v" = cached ] && echo on || echo off)
  read -r rps p50 p99 codes < <(load "$port" "$ada" /api/todos)
  echo "| \`GET /api/todos\`, 1,000 of 100,000 to-dos | $label | $rps | $p50 | $p99 | $codes |"
  read -r rps p50 p99 codes < <(load "$port" "$ada" /api/todos "If-None-Match: $etag")
  echo "| \`GET /api/todos\` with a current \`If-None-Match\` | $label | $rps | $p50 | $p99 | $codes |"
  read -r rps p50 p99 codes < <(load "$port" "$ada" /api/todos/99500)
  echo "| \`GET /api/todos/99500\` | $label | $rps | $p50 | $p99 | $codes |"
  kill "$pid"; wait "$pid" 2>/dev/null || true
  port=$((port + 1))
done
