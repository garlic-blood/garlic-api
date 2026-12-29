#!/usr/bin/env bash
# Runs the HttpArena and the-benchmarker (v2) profiles against examples/bench_server on garlic's
# http and against the same routes on ASP.NET Core minimal APIs (.NET 11, JIT and Native AOT),
# with the methods of bench/todos.sh: pinned CPUs, a warm-up, then one timed oha run per
# connection count. Prints one Markdown table per profile. Needs blood, dotnet 11, oha, node,
# python3, curl and taskset on PATH, and network access to fetch the suites' inputs.
#
#     bench/suites.sh                                  # every profile
#     PROFILES="arena-json tb-deserialization" bench/suites.sh
#     SECONDS_PER_RUN=30 CONNECTIONS="1 64 512" SERVERS=garlic bench/suites.sh
set -euo pipefail
cd "$(dirname "$0")/.."
duration="${SECONDS_PER_RUN:-10}s"
# ASP.NET's JIT build takes about 8 s of load to reach its steady rate.
warmup="${WARMUP_SECONDS:-15}s"
read -r -a connections <<< "${CONNECTIONS:-1 32 256}"
server_cpus="${SERVER_CPUS:-0,1}"
load_cpus="${LOAD_CPUS:-2,3}"
read -r -a profiles <<< "${PROFILES:-arena-get arena-post arena-json tb-root tb-user-id tb-user-post tb-serialization tb-deserialization}"
threads=$(taskset -c "$server_cpus" nproc)
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
. bench/lib.sh

# The suites' own inputs, at the commits these profiles were written against.
arena=3ac680ccf916007f59b6ac64cdb870aef9d76641
benchmarker=44a3431d2a7e769678aac183110dd5d4437e5ec5
mkdir -p "$out/fetched" "$out/corpus"
curl -fsSL "https://raw.githubusercontent.com/http-arena/HttpArena/$arena/scripts/json_bodies.py" -o "$out/fetched/json_bodies.py"
curl -fsSL "https://raw.githubusercontent.com/the-benchmarker/web-frameworks/$benchmarker/deserialization.json" -o "$out/deserialization.json"
# HttpArena's json corpus: 4,096 bodies of 2 to 24 KiB, checked against its fingerprint. Its
# 9-digit id placeholders get fixed random digits here (gcannon draws new ones per request), and
# each body becomes one line for oha -Z.
(cd "$out/corpus" && python3 -I "$out/fetched/json_bodies.py" --ensure "$out/corpus/json" >/dev/null)
python3 -I - "$out/corpus/json" "$out/json.lines" <<'EOF'
import pathlib, random, re, sys
random.seed(2026)
with open(sys.argv[2], "wb") as out:
    for p in sorted(pathlib.Path(sys.argv[1]).glob("*.raw")):
        body = p.read_bytes().split(b"\r\n\r\n", 1)[1]
        body = re.sub(rb"\{RAND:100000000:999999999\}", lambda m: str(random.randint(100000000, 999999999)).encode(), body)
        assert b"\n" not in body and b"\r" not in body
        out.write(body + b"\n")
EOF
head -n 1 "$out/json.lines" > "$out/json.one"

blood build bench_server.main -o "$out/garlic" >/dev/null
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
dotnet publish bench/aspnet-suites -c Release --artifacts-path "$out/dotnet-jit" -o "$out/aspnet-jit" >/dev/null
dotnet publish bench/aspnet-suites -c Release -p:PublishAot=true --artifacts-path "$out/dotnet-aot" -o "$out/aspnet-aot" >/dev/null

# One request of profile $profile, with curl.
send() {
  local u="http://127.0.0.1:$1"
  case "$profile" in
    arena-get) curl -s -o /dev/null "$u/baseline11?a=13&b=42" ;;
    arena-post) curl -s -o /dev/null -d 20 "$u/baseline11?a=13&b=42" ;;
    arena-json) curl -s -o /dev/null -H 'Content-Type: application/json' --data-binary @"$out/json.one" "$u/json?k=123456789" ;;
    tb-root) curl -s -o /dev/null "$u/" ;;
    tb-user-id) curl -s -o /dev/null "$u/user/00000042" ;;
    tb-user-post) curl -s -o /dev/null -X POST -H 'Content-Type: text/plain' "$u/user" ;;
    tb-serialization) curl -s -o /dev/null "$u/serialization?seed=abcdefgh" ;;
    tb-deserialization) curl -s -o /dev/null -H 'Content-Type: application/json' --data-binary @"$out/deserialization.json" "$u/deserialization" ;;
  esac
}
# oha's arguments for profile $profile. Random parts of a URL come from --rand-regex-url.
oha_args() {
  local u="http://127.0.0.1:$1"
  case "$profile" in
    arena-get) args=("$u/baseline11?a=13&b=42") ;;
    arena-post) args=(-m POST -d 20 "$u/baseline11?a=13&b=42") ;;
    arena-json) args=(-m POST -H 'Content-Type: application/json' -Z "$out/json.lines" --rand-regex-url "$u/json\\?k=[1-9][0-9]{8}") ;;
    tb-root) args=("$u/") ;;
    tb-user-id) args=(--rand-regex-url "$u/user/[0-9]{8}") ;;
    tb-user-post) args=(-m POST -H 'Content-Type: text/plain' "$u/user") ;;
    tb-serialization) args=(--rand-regex-url "$u/serialization\\?seed=[a-z]{8}") ;;
    tb-deserialization) args=(-m POST -H 'Content-Type: application/json' -D "$out/deserialization.json" "$u/deserialization") ;;
  esac
}
title() {
  case "$1" in
    arena-get) echo "HttpArena baseline: GET /baseline11?a=13&b=42" ;;
    arena-post) echo "HttpArena baseline: POST /baseline11?a=13&b=42 with a Content-Length body" ;;
    arena-json) echo "HttpArena json: POST /json?k=<random>, 4,096 bodies of 2 to 24 KiB" ;;
    tb-root) echo "the-benchmarker v2: GET /" ;;
    tb-user-id) echo "the-benchmarker v2: GET /user/<random 8 digits>" ;;
    tb-user-post) echo "the-benchmarker v2: POST /user" ;;
    tb-serialization) echo "the-benchmarker v2: GET /serialization?seed=<random>" ;;
    tb-deserialization) echo "the-benchmarker v2: POST /deserialization, the 100-item fixture" ;;
    *) echo "suites.sh: no profile named $1" >&2; exit 1 ;;
  esac
}

machine
expect=200
port=8301
for profile in "${profiles[@]}"; do
  echo
  echo "### $(title "$profile")"
  echo
  header
  p=$((port++)); run "garlic bench_server, $threads threads" $p "$out/garlic" $p
  p=$((port++)); run "ASP.NET Core 11, JIT" $p dotnet "$out/aspnet-jit/Suites.dll" $p
  p=$((port++)); run "ASP.NET Core 11, Native AOT" $p "$out/aspnet-aot/Suites" $p
done
