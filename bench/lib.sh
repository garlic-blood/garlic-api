# Shared by bench/todos.sh and bench/suites.sh: starts a server pinned to $server_cpus, loads it
# with oha pinned to $load_cpus, and prints one Markdown table row.
#
# The caller sets: connections (array), duration, warmup, server_cpus, load_cpus, out (a scratch
# directory) and expect (the status every answer must have). For the profile being measured it
# defines `send PORT`, one request with curl that fails while nothing answers, and `oha_args PORT`,
# which sets the array `args` to oha's request arguments. It may define `prepare PORT`, run once
# the server answers. Setting SERVERS to a regular expression measures only the rows whose name matches.

now_ms() { date +%s%3N; }
# mb PID FIELD: VmRSS is resident memory now, VmHWM the peak so far.
mb() { awk -v f="$2:" '$1 == f { printf "%.1f", $2 / 1024 }' "/proc/$1/status"; }
# cpu_ticks PID: user plus system CPU time the process has used, in clock ticks.
cpu_ticks() { awk '{ print $14 + $15 }' "/proc/$1/stat"; }
prepare() { :; }

# load PORT CONNECTIONS DURATION -> "requests/s p50_ms p99_ms requests". Fails unless every
# answer had status $expect.
load() {
  local args=()
  oha_args "$1"
  taskset -c "$load_cpus" oha -z "$3" -c "$2" --no-tui --output-format json "${args[@]}" > "$out/oha.json"
  node -e '
    const r = require(process.argv[1]);
    const want = process.argv[2];
    const codes = Object.keys(r.statusCodeDistribution);
    if (r.summary.successRate < 1 || codes.length !== 1 || codes[0] !== want)
      throw new Error(`expected only ${want}, got ${JSON.stringify(r.statusCodeDistribution)} ${JSON.stringify(r.errorDistribution)}`);
    const ms = (s) => (s * 1000).toFixed(2);
    console.log(Math.round(r.summary.requestsPerSec), ms(r.latencyPercentiles.p50), ms(r.latencyPercentiles.p99), r.statusCodeDistribution[want]);
  ' "$out/oha.json" "$expect"
}

# header: the table's header and rule lines for $connections.
header() {
  local head="| Server |" rule="|---|"
  for c in "${connections[@]}"; do head+=" req/s ($c conn) | p50 ms | p99 ms |"; rule+="---:|---:|---:|"; done
  echo "$head CPU µs/req | first response ms | RSS idle MB | RSS peak MB |"
  echo "$rule---:|---:|---:|---:|"
}

# run NAME PORT COMMAND...: starts COMMAND, which serves on PORT, and prints its row. The first
# response is timed from the start to the first answer to `send`. A warm-up at the most
# connections comes before the timed runs.
run() {
  local name="$1" port="$2"; shift 2
  # SERVERS, an extended regular expression, measures only the rows whose name matches it.
  [[ -z ${SERVERS:-} || $name =~ $SERVERS ]] || return 0
  local start; start=$(now_ms)
  taskset -c "$server_cpus" "$@" >/dev/null 2>&1 &
  local pid=$!
  until send "$port"; do sleep 0.005; done
  local ready=$(( $(now_ms) - start ))
  prepare "$port"
  local idle; idle=$(mb "$pid" VmRSS)
  load "$port" "${connections[-1]}" "$warmup" >/dev/null
  local row="| $name |" rps p50 p99 n before after
  for c in "${connections[@]}"; do
    before=$(cpu_ticks "$pid")
    read -r rps p50 p99 n < <(load "$port" "$c" "$duration")
    after=$(cpu_ticks "$pid")
    row+=" $rps | $p50 | $p99 |"
  done
  # Server CPU time per request in the run with the most connections.
  local us; us=$(awk -v t=$(( after - before )) -v hz="$(getconf CLK_TCK)" -v n="$n" 'BEGIN { printf "%.0f", t / hz * 1e6 / n }')
  local loaded; loaded=$(mb "$pid" VmHWM)
  kill "$pid"; wait "$pid" 2>/dev/null || true
  echo "$row $us | $ready | $idle | $loaded |"
}

# machine: what the numbers were measured on.
machine() {
  echo "Machine: $(lscpu | sed -n 's/^Model name: *//p'), $(nproc) CPUs, $(free -g | awk '/^Mem:/ { print $2 }') GB, Linux $(uname -r). Servers on CPUs $server_cpus, oha on CPUs $load_cpus."
  echo "Versions: $(blood --version | cut -d' ' -f1-2), .NET SDK $(dotnet --version), $(oha --version). $duration per run after $warmup of warm-up."
}
