# Benchmarks

The Garlic web framework against ASP.NET Core 11, on the same machine.

The to-do API in [examples/todo_api](../examples/todo_api) and the same API on ASP.NET Core minimal APIs, modeled on Microsoft's TodosApi in [aspnet/Benchmarks](https://github.com/aspnet/Benchmarks/tree/main/src/BenchmarksApps/TodosApi). Both keep to-dos in memory, check HS256 JWT bearer tokens, apply the same scope policies and validation rules, and serve OpenAPI. oha loads an authenticated `GET /api/todos/1` and a validated `POST /api/todos` for 10 seconds at each connection count, after 15 seconds of warm-up.

## Authenticated GET /api/todos/1

| Server | req/s (1 conn) | req/s (32 conn) | p50 ms | p99 ms | req/s (256 conn) | p99 ms | CPU µs/req | first response ms | RSS idle MB | RSS peak MB |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Garlic, 2 threads | 17744 | 179659 | 0.17 | 0.37 | 187237 | 2.71 | 10 | 8 | 3.1 | 5.0 |
| Garlic, 1 thread | 18042 | 95631 | 0.32 | 0.67 | 100250 | 4.23 | 10 | 9 | 2.7 | 4.5 |
| Garlic, todo_api as shipped (2 threads) | 14561 | 96380 | 0.29 | 0.91 | 125875 | 4.04 | 15 | 10 | 3.4 | 5.4 |
| Garlic, 2 threads, authentication off | 19557 | 208538 | 0.15 | 0.31 | 214555 | 2.22 | 8 | 9 | 3.2 | 4.8 |
| ASP.NET Core 11, JIT | 10689 | 55465 | 0.53 | 1.42 | 56030 | 10.60 | 34 | 356 | 83.7 | 127.6 |
| ASP.NET Core 11, Native AOT | 9547 | 43308 | 0.65 | 2.04 | 49203 | 10.58 | 39 | 52 | 33.3 | 85.2 |

## Validated POST /api/todos

| Server | req/s (1 conn) | req/s (32 conn) | p50 ms | p99 ms | req/s (256 conn) | p99 ms | CPU µs/req | first response ms | RSS idle MB | RSS peak MB |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Garlic, 2 threads | 16349 | 123645 | 0.25 | 0.49 | 133686 | 4.71 | 14 | 9 | 3.1 | 8.3 |
| Garlic, 1 thread | 16224 | 61802 | 0.47 | 1.29 | 70290 | 5.57 | 14 | 9 | 2.8 | 6.8 |
| Garlic, todo_api as shipped (2 threads) | 12489 | 79748 | 0.36 | 1.16 | 82336 | 9.38 | 24 | 8 | 3.5 | 631.6 |
| Garlic, 2 threads, authentication off | 17532 | 139576 | 0.20 | 0.60 | 134961 | 4.18 | 14 | 13 | 3.0 | 8.1 |
| ASP.NET Core 11, JIT | 9336 | 41515 | 0.65 | 3.13 | 45506 | 12.51 | 43 | 333 | 83.7 | 141.9 |
| ASP.NET Core 11, Native AOT | 7263 | 33170 | 0.82 | 3.46 | 36157 | 13.89 | 54 | 53 | 33.2 | 85.7 |

`CPU µs/req` is the server's user and system time over the run divided by the requests it answered. The p50 and p99 columns next to a connection count belong to it.

## Other request shapes

The HttpArena and the-benchmarker (v2) profiles, against [examples/bench_server](../examples/bench_server) and the same routes on ASP.NET Core. Requests a second over 32 connections:

| Profile | Garlic, 2 threads | ASP.NET JIT | ASP.NET Native AOT | Garlic RSS peak MB | ASP.NET JIT RSS peak MB |
|---|---:|---:|---:|---:|---:|
| HttpArena baseline: `GET /baseline11` | 218464 | 105431 | 102504 | 3.9 | 101.6 |
| HttpArena baseline: `POST /baseline11` with a body | 215396 | 94134 | 90350 | 4.0 | 102.9 |
| HttpArena json: `POST /json`, bodies of 2 to 24 KiB | 13283 | 8267 | 7095 | 9.3 | 129.7 |
| the-benchmarker: `GET /` | 249186 | 118707 | 116818 | 4.0 | 73.4 |
| the-benchmarker: `GET /user/{id}` | 187150 | 97595 | 91662 | 3.9 | 90.5 |
| the-benchmarker: `POST /user` | 238687 | 114167 | 108129 | 3.9 | 74.0 |
| the-benchmarker: `GET /serialization` | 206357 | 72479 | 65465 | 4.4 | 93.9 |
| the-benchmarker: `POST /deserialization`, 100 items | 21215 | 30069 | 26909 | 5.1 | 104.2 |

## What the numbers say

- On two threads, Garlic answered about 2.5 to 3 times as many requests as ASP.NET's JIT build over 32 connections: 180k authenticated `GET`s a second against 55k, and 124k validated `POST`s against 42k. A second run gave 152k and 123k. On one thread it still answered about 1.6 times as many, while ASP.NET used both cores.
- Garlic's p99 latency stayed under 1.3 ms at 32 connections and under 6 ms at 256, apart from the shipped example's. ASP.NET's reached 1.4 to 3.5 ms and 10 to 14 ms.
- Garlic started answering in about 10 ms and stayed under 10 MB, apart from the shipped example's store (see below). The JIT build took about 350 ms to answer and grew to 130 to 140 MB; Native AOT took about 50 ms and about 85 MB.
- Authentication and authorization cost Garlic about 1.9 µs of CPU per `GET` and 2.1 µs per `POST`, measured as the difference from the authentication-off build in five alternating rounds. About a third of it is verifying the token (HMAC, claim checks and base64). The rest is building the caller's principal from the token's claims, handing it to the handler through `garlic.authz.Caller`, and the locks on that path.
- The example's `GET` reads the in-memory store directly. Reading it through `garlic.cache`'s HybridCache cost about 2.5 µs more per request, because a hit decodes the to-do from JSON, so the example no longer caches it. A HybridCache that can't store a value now calls the factory without any lookup.
- Garlic answered more in every other profile except `/deserialization`, the 100-item JSON body, where ASP.NET's JIT build was about 40% ahead.

## What makes the comparison uneven

- The ASP.NET rows are from Blood 0.0.19's run on the same machine and the same scripts; ASP.NET hasn't changed since, so it wasn't rerun. The Garlic rows are on Blood 0.0.25, which on unchanged code is about 40% faster than 0.0.19 on one thread over 32 connections and up to 10% slower on four threads. bench/garlic's one-thread `GET` rose from 74k to 94k a second between the two; on two threads it moved within the spread between runs.
- `Garlic, 2 threads` and `1 thread` run [bench/garlic](../bench/garlic/main.blood): todo_api's API, handlers, policies and middleware, with a store that numbers to-dos from a counter and keeps at most 10,000, as the ASP.NET app does, and without the example's rate limiter or output cache. Its HybridCache stores nothing, as bench/aspnet caches nothing.
- `todo_api as shipped` runs the example's whole pipeline: request logging (one line per request, discarded by the harness), request and response compression, timeouts, health checks, CORS policies, output and response caching, and the rest. That costs it about 25% of its `GET` throughput against `Garlic, 2 threads`. It keeps the example's rate limiter and store, with the limits and caps raised to a billion so one token's load isn't refused. Its store then keeps every to-do it's sent, so its `POST` peak memory measures over a million stored to-dos, not Garlic. It caches as the example ships: the list goes through the output cache, and each `POST` drops the caller's cached list. Its writes limit authenticates each `POST` a second time.
- ASP.NET's thread pool uses both server CPUs in every row; Garlic's `1 thread` rows use one.
- oha runs on the same 4-vCPU virtual machine, on the other two CPUs. Runs vary by about 10%.

## How they were run

The machine is described above. Servers were pinned to CPUs 0 and 1 and oha 1.17.0 to CPUs 2 and 3, with .NET SDK 11.0.101. Every timed request had to answer with the expected status. To run them yourself, with `blood`, `dotnet` 11, `oha`, `node`, `openssl` and `taskset` on your `PATH`:

```sh
bench/todos.sh                                            # every row
SERVERS='bench/garlic|shipped|authentication off' bench/todos.sh   # Garlic rows only
bench/suites.sh                                           # the other request shapes
SERVERS=Garlic bench/suites.sh
```
