#!/usr/bin/env bash
# Compares examples/todo_api on plasma with the same API on ASP.NET Core minimal APIs (.NET 11,
# JIT and Native AOT), both with in-memory storage. Loads an authenticated GET and a validated
# POST with oha at several connection counts, and prints one Markdown table per request. Needs
# blood, dotnet 11, oha, node, openssl and taskset on PATH.
#
#     bench/todos.sh                                   # 10 s per run, 1, 32 and 256 connections
#     SECONDS_PER_RUN=30 CONNECTIONS="1 64 512" bench/todos.sh
#     SERVER_CPUS=0,1 LOAD_CPUS=2,3 bench/todos.sh     # the default split on a 4-CPU machine
#     SERVERS="shipped|bench/plasma" bench/todos.sh    # only rows whose name matches
#
# Servers run pinned to SERVER_CPUS and oha to LOAD_CPUS, so the two don't take turns on the
# same cores. Each server starts fresh for each request kind, answers its first request, gets
# WARMUP_SECONDS of untimed load at the most connections (JIT tiering, pools), then one timed
# run per connection count.
set -euo pipefail
cd "$(dirname "$0")/.."
duration="${SECONDS_PER_RUN:-10}s"
# ASP.NET's JIT build takes about 8 s of load to reach its steady rate.
warmup="${WARMUP_SECONDS:-15}s"
read -r -a connections <<< "${CONNECTIONS:-1 32 256}"
server_cpus="${SERVER_CPUS:-0,1}"
load_cpus="${LOAD_CPUS:-2,3}"
threads=$(taskset -c "$server_cpus" nproc)
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

# bench/plasma isn't a workspace member, so build it in a copy of the workspace that adds it.
stage="$out/stage"
mkdir -p "$stage/bench"
cp -r mcp plasma examples package.lock "$stage/"
cp -r bench/plasma "$stage/bench/"
sed 's#"examples/\*"\]#"examples/*", "bench/plasma"]#' workspace.blood > "$stage/workspace.blood"
grep -q '"bench/plasma"' "$stage/workspace.blood" || { echo "todos.sh: can't add bench/plasma to workspace.blood's members" >&2; exit 1; }
(cd "$stage" && blood build plasma_bench.main -o "$out/plasma" >/dev/null)
# examples/todo_api as shipped, except for its limits, which a single-token load would hit at
# once: the rate limits (100 requests a minute per client address, 20 writes a minute per
# caller, else 429) and the store's caps (1,000 to-dos per caller, 100,000 overall, else 409)
# are raised to a billion. The limiter and the cap checks still run on every request. The
# example has no flag for these, so the change is made in the staged copy only.
api="$stage/examples/todo_api/api.blood"
sed -i -E 's/permits: (100|20),/permits: 1_000_000_000,/; s/^(pub const MAX_TODOS(_PER_CALLER)?: u64 = )[0-9_]+$/\11_000_000_000/' "$api"
[[ $(grep -c 'permits: 1_000_000_000,' "$api") == 2 && $(grep -cE '^pub const MAX_TODOS(_PER_CALLER)?: u64 = 1_000_000_000$' "$api") == 2 ]] || { echo "todos.sh: can't raise examples/todo_api's rate limits and store caps" >&2; exit 1; }
(cd "$stage" && blood build todo_api.main -o "$out/todo-api" >/dev/null)
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
dotnet publish bench/aspnet -c Release --artifacts-path "$out/dotnet-jit" -o "$out/aspnet-jit" >/dev/null
dotnet publish bench/aspnet -c Release -p:PublishAot=true --artifacts-path "$out/dotnet-aot" -o "$out/aspnet-aot" >/dev/null

# Both servers verify HS256 tokens signed with this secret, minted with examples/todo_api's claims.
export TODO_API_JWT_SECRET; TODO_API_JWT_SECRET=$(openssl rand -hex 32)
reader=$("$out/plasma" token ada)
writer=$("$out/plasma" token ada --scope todos:write)
body='{"title":"Buy milk","tags":["home","errand"],"link":"https://example.com/milk"}'

. bench/lib.sh

# The request of kind $kind: GET reads to-do 1 with a reader's token, POST creates one with a
# writer's.
send() {
  if [[ $kind == get ]]; then
    curl -s -o /dev/null -H "Authorization: Bearer $reader" "http://127.0.0.1:$1/api/todos/1"
  else
    curl -s -o /dev/null -H "Authorization: Bearer $writer" -H 'Content-Type: application/json' -d "$body" "http://127.0.0.1:$1/api/todos"
  fi
}
oha_args() {
  if [[ $kind == get ]]; then
    args=(-H "Authorization: Bearer $reader" "http://127.0.0.1:$1/api/todos/1")
  else
    args=(-m POST -H "Authorization: Bearer $writer" -H 'Content-Type: application/json' -d "$body" "http://127.0.0.1:$1/api/todos")
  fi
}
# The GET reads to-do 1, so create it.
prepare() { if [[ $kind == get ]]; then kind=post send "$1"; fi; }

machine
port=8301
for kind in get post; do
  if [[ $kind == get ]]; then expect=200; title="Authenticated GET /api/todos/1"; else expect=201; title="Validated POST /api/todos"; fi
  echo
  echo "### $title"
  echo
  header
  p=$((port++)); run "plasma, 1 thread (bench/plasma)" $p env PLASMA_THREADS=1 "$out/plasma" serve $p
  p=$((port++)); run "plasma, $threads threads (bench/plasma)" $p env PLASMA_THREADS="$threads" "$out/plasma" serve $p
  # examples/todo_api with its whole pipeline, one thread per CPU it may use, rate limits raised.
  p=$((port++)); run "plasma, todo_api as shipped ($threads threads, limits raised)" $p "$out/todo-api" serve $p
  p=$((port++)); run "plasma, $threads threads, authentication off" $p env PLASMA_THREADS="$threads" "$out/plasma" serve-anonymous $p
  p=$((port++)); run "ASP.NET Core 11, JIT" $p dotnet "$out/aspnet-jit/TodoApi.dll" $p
  p=$((port++)); run "ASP.NET Core 11, Native AOT" $p "$out/aspnet-aot/TodoApi" $p
done
