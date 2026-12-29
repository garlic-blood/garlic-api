<div align="center">

<img src="docs/assets/garlic-api.svg" alt="garlic-api" width="460">

**Web APIs for Blood, in the style of ASP.NET Core.**

[Get started](#get-started) · [Docs](docs/guide.md) · [Examples](examples/) · [The Garlic family](#the-garlic-family)

[![CI](https://github.com/garlic-blood/garlic-api/actions/workflows/ci.yml/badge.svg)](https://github.com/garlic-blood/garlic-api/actions/workflows/ci.yml)
[![Blood 0.0.25](https://img.shields.io/badge/Blood-0.0.25-B3122E)](https://github.com/anomalyco/blood)
[![MIT license](https://img.shields.io/badge/license-MIT-2A1215)](LICENSE)

</div>

> [!WARNING]
> **Garlic is early pre-alpha, like Blood itself, and will change a lot.** Nothing is released or tagged yet, so pin a commit. Blood's cryptography and TLS are unaudited. **Do not use them in production.**

garlic-api brings the conventions of ASP.NET Core minimal APIs in .NET 11 to [Blood](https://github.com/anomalyco/blood), with a few ideas from Effect's [`@effect/platform`](https://effect.website) HttpApi. Routing, parameter binding, typed results and route groups come from Blood's `@derive(http.Api)`; garlic-api adds what it lacks and doesn't wrap it.

- **Secure by default.** Every route needs a signed-in caller unless it says `public: true`, so a forgotten endpoint fails closed. The default stack adds security headers, loopback-only hosts, timeouts and rate limits.
- **Rules you write once.** Validation attributes on fields check every request body and become the JSON Schema in your OpenAPI document. Authorization policies are types, so a misspelled policy doesn't compile.
- **Layers, not a container.** Each part is its own package, wired with Blood layers and `provide`. Tests replace any of them, and `http.TestServer` runs the whole pipeline without a socket.
- **Fast.** On two threads it answers about 2.5 to 3 times as many authenticated requests as ASP.NET Core's JIT build, starts in about 10 ms and stays under 10 MB ([benchmarks](docs/benchmarks.md)).
- **One server for an API and MCP.** `garlic.host` serves a REST API and an MCP endpoint on one port behind one set of layers. The MCP side was [garlic-mcp](https://github.com/garlic-blood/garlic-mcp), now archived. Its successor, [bloody-mcp](https://github.com/dbettin/bloody-mcp), runs on Blood's `http` and doesn't share garlic-api's layers yet.

## Get started

There is no package registry for Blood; packages install from Git. garlic-api has no release yet, so pin a commit from `main`. Name the packages you use in `package.blood`:

```rust
deps: [
    Dep { name: "garlic.stack", source: .Git { url: "https://github.com/garlic-blood/garlic-api.git", rev: "COMMIT", path: "pkg/stack" }, caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
    Dep { name: "garlic.validation", source: .Git { url: "https://github.com/garlic-blood/garlic-api.git", rev: "COMMIT", path: "pkg/validation" }, caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
    // ... one line per Garlic package you name in code
    Dep { name: "http", source: .Blood, caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
]
```

Then run `blood pkg lock`. The first time, it prints the `grants` the packages need; paste them into `package.blood` and run it again.

Or paste this prompt into your coding agent:

```text
Add garlic-api from https://github.com/garlic-blood/garlic-api to this Blood project. Read its README and docs/guide.md first.
```

### Define an API

A service with `@derive(http.Api)` is the API. Attributes mark public routes and require policies, and derives turn them into authorization rules and validation:

```rust
namespace notes

@derive(std.Json, garlic.validation.Validate)
pub struct NewNote {
    @garlic.validation.Validate(required: true, max_length: 200)
    pub text: str = "",
}

@derive(std.Json)
pub struct Note {
    pub id: u64,
    pub text: str,
}

/// Writing needs the `notes:write` scope.
@derive(Copy)
pub struct Writer {}

impl garlic.authz.PolicyType for Writer {
    fn policy() -> garlic.authz.Policy { garlic.authz.Policy.named("writer").require_scope(["notes:write"]) }
}

@derive(http.Api, garlic.authz.Authorization, garlic.validation.Validated)
@http.Api(prefix: "/api")
pub service Notes {
    @http.get(path: "/hello", public: true)
    fn hello() -> str

    @http.get(path: "/notes/{id}")
    fn get(id: u64) -> Note fails { garlic.results.NotFound }

    @http.post(path: "/notes", status: 201)
    @garlic.authz.require(policy: Writer)
    fn create(input: NewNote) -> Note fails { http.Answered }
}
```

Every route without `public: true` needs a signed-in caller. The return type and the `fails` row are the typed results: `get` answers `200` with a `Note` or `404`, and `create` answers `400` with every field that broke a rule.

### Write the handlers

A layer implements the service. `NotesApp` hands each request the caller that `Authorize` found and checks bodies in front of the handlers:

```rust
pub layer NotesLive: Notes needs { garlic.auth.CurrentUser } {
    fn hello() -> str { "hello" }
    fn get(id: u64) -> Note fails { garlic.results.NotFound } { fail garlic.results.NotFound {} }
    fn create(input: NewNote) -> Note fails { http.Answered } { Note { id: 1, text: input.text.clone() } }
}

pub layer NotesApp: http.App needs { garlic.authz.Caller, garlic.validation.Messages } {
    fn routes(mut b: http.RouterBuilder) fails { http.RouteConflict } {
        let _ = Notes.Http.Routes.register(mut b, 0)?
    }
    fn handle(mut req: http.Request) -> http.Response {
        provide { garlic.auth.CurrentUser.Of(garlic.authz.Caller.find()), NotesLive, Notes.Validated, Notes.Http.App } { http.App.handle(mut req) }
    }
}
```

### Serve it

`garlic.stack.serve_api_on` serves the app inside the default layers. The defaults include security headers, loopback-only hosts, 30-second timeouts, compression, `ETag`s, `/health/live` and `/health/ready`, and a request log. Services every thread shares go around `garlic.host.serve_parallel`, and each thread builds its own pipeline:

```rust
fn shard(listener: std.os.Fd) needs { garlic.validation.Messages, garlic.auth.Authenticator, garlic.harden.ClientInfo, garlic.harden.RateLimitStore, garlic.observe.HttpMetrics, std.sys.Net, std.sys.Poll, std.sys.Clock } fails { std.sys.IoError } {
    let api: garlic.stack.ApiOptions = garlic.stack.ApiOptions { contract: Notes.Http.contract(), authorization: Notes.authorization() }
    provide {
        std.Log.Null, garlic.observe.TaggedLog, garlic.health.HealthChecks.None, garlic.authz.Caller.Slot,
        NotesApp, http.Exchange.FromApp, http.SseHub.None, http.Ticker.None,
    } {
        garlic.stack.serve_api_on(listener, api)?
    }
}

pub fn main() -> u8 needs { std.sys.Env, std.sys.Stdio, std.sys.Net, std.sys.Poll, std.sys.Clock } {
    let .Some(secret) = std.sys.Env.var("NOTES_JWT_SECRET") else { return 2 }
    let served: Result<(), str> = try {
        let key: jwt.VerifyingKey = jwt.VerifyingKey.hs256(std.bytes.of_str(secret))?
        let bearer = garlic.auth.JwtBearerOptions { issuer: "https://login.example.com", audience: "notes" }
        provide {
            std.tasks.PoolTasks, garlic.validation.Messages.English,
            garlic.auth.Authenticator.JwtBearer(move key, bearer),
            garlic.harden.Peer.Unknown, garlic.harden.ClientInfo.Direct,
            garlic.harden.RateLimitStore.Memory(garlic.harden.RateLimitOptions {}),
            garlic.observe.HttpMetrics.Memory(garlic.observe.HttpMetricsOptions {}),
        } {
            garlic.host.serve_parallel(8080, std.tasks.Tasks.width()) { listener => try shard(listener) }?
        }
        .Ok(())
    } catch {
        std.sys.IoError { kind, path } => .Err(std.text.show(std.sys.IoError { kind, path })),
        // The secret is under 32 bytes, or a layer refused its options.
        _ => .Err("refused to start"),
    }
    if served is .Err(e) {
        std.sys.Stdio.eprintln("notes: $e")
        return 1
    }
    0
}
```

```sh
$ curl -i http://127.0.0.1:8080/api/hello                       # 200, with security headers
$ curl -i -X POST http://127.0.0.1:8080/api/notes -d '{}'       # 401, WWW-Authenticate: Bearer
$ curl -i -H 'Host: evil.example' http://127.0.0.1:8080/api/hello  # 400
```

A rule that names an unknown operation, or an option a layer refuses, stops the server before it accepts a connection, with an error that starts with `configuration:`.

### Test it

`http.TestServer` runs the same layers without a socket:

```rust
test "anyone says hello, writing needs a token, and bodies are validated" {
    let key: jwt.VerifyingKey = jwt.VerifyingKey.hs256(std.bytes.of_str(SECRET))?
    provide {
        std.sys.Clock.Fixed, garlic.validation.Messages.English,
        garlic.auth.Authenticator.JwtBearer(move key, bearer), garlic.authz.Caller.Slot,
        NotesApp, http.Exchange.FromApp,
        garlic.authz.Authorize(Notes.Http.contract(), Notes.authorization()),
    } {
        let srv: http.TestServer = http.TestServer.new()?
        assert srv.get("/api/hello").body_text()? == "hello"
        assert srv.call(http.TestReq.post("/api/notes").body_json("{\"text\":\"hi\"}")).status == 401
        assert srv.call(http.TestReq.post("/api/notes").bearer(token).body_json("{\"text\":\"\"}")).status == 400
        assert srv.call(http.TestReq.post("/api/notes").bearer(token).body_json("{\"text\":\"hi\"}")).status == 201
    }
}
```


The [`examples/`](examples/) folder has more: [`todo_api`](examples/todo_api) is a complete to-do API with every package below, its OpenAPI document, rate limits, caching, metrics for admins and tests on real sockets. [`web_app`](examples/web_app) serves HTML pages with [blood-web](https://github.com/anomalyco/blood-web), and [`bench_server`](examples/bench_server) is the server behind the benchmarks. The archived garlic-mcp's [`shared_server`](https://github.com/garlic-blood/garlic-mcp/tree/main/examples/shared_server) serves this API and an MCP endpoint on one port.

## Packages

| Package | What it holds |
|---|---|
| [`garlic.stack`](pkg/stack/) | `serve_api_on`, which serves an API inside every default layer, in a fixed order with secure defaults |
| [`garlic.validation`](pkg/validation/) | `@derive(garlic.validation.Validate)` rules on fields, which also become JSON Schema, and `Validated`, which checks every body before its handler runs |
| [`garlic.auth`](pkg/auth/) | `Authenticator` (JWT bearer, API keys, and several named schemes on one API), `CurrentUser`, and OAuth protected resource metadata (RFC 9728) |
| [`garlic.authz`](pkg/authz/) | Policies, endpoint rules from `@garlic.authz.require`, and the `Authorize` layer |
| [`garlic.jose`](pkg/jose/), [`garlic.jwks`](pkg/jwks/) | RSA, ECDSA and EdDSA tokens, JWK Sets, and keys fetched from an identity provider |
| [`garlic.harden`](pkg/harden/) | Security headers, CORS, allowed hosts, forwarded headers, HTTPS redirection, rate limits and request timeouts |
| [`garlic.cache`](pkg/cache/) | `HybridCache` in memory or Redis, output caching, `Cache-Control` rules and `ETag`s |
| [`garlic.openapi`](pkg/openapi/) | OpenAPI 3.2 documents (or 3.1, for older tools), with schemas from your types, event streams, and security from your rules |
| [`garlic.config`](pkg/config/) | Typed settings from a file, environment variables and flags, validated at startup, with secrets that never show |
| [`garlic.versioning`](pkg/versioning/) | API versions read from the URL, a header, the query or the media type, with deprecation headers and one OpenAPI document per version |
| [`garlic.sse`](pkg/sse/) | Typed Server-Sent Events, with event ids, `Last-Event-ID` resumption and `retry` |
| [`garlic.health`](pkg/health/), [`garlic.observe`](pkg/observe/), [`garlic.compress`](pkg/compress/) | Health probes; request logs, traces and metrics; compression |
| [`garlic.host`](pkg/host/) | Several HTTP surfaces on one server, and one thread per core |
| [`garlic.core`](pkg/core/), [`garlic.results`](pkg/results/) | The caller (`Principal`), and the `NotFound`, `BadRequest`, `Forbidden` and `Conflict` results |
| [`garlic.forms`](pkg/forms/), [`garlic.web`](pkg/web/) | Uploads, and HTML pages with blood-web |

For a database, [garlic-orm](https://github.com/garlic-blood/garlic-orm)'s `garlic.orm.web` runs migrations at startup and adds a readiness check.

## Documentation

[docs/guide.md](docs/guide.md) covers each package, with what it maps to in .NET:

- [Defining endpoints](docs/guide.md#defining-endpoints) and [validation](docs/guide.md#validation)
- [Authentication and authorization](docs/guide.md#authentication-and-authorization), including keys from an identity provider
- [Hardening](docs/guide.md#hardening): proxies, rate limits, timeouts and CORS
- [Caching](docs/guide.md#caching) and [OpenAPI](docs/guide.md#openapi)
- [Putting it together](docs/guide.md#putting-it-together): the default stack and its order
- [One server for an API and MCP](docs/guide.md#one-server-for-an-api-and-mcp) and [every core](docs/guide.md#every-core)
- [Not yet ported](docs/guide.md#not-yet-ported)

## Repository

| Directory | Contents |
|---|---|
| [`pkg/`](pkg/) | The packages |
| [`examples/`](examples/) | Complete apps, each with tests |
| [`docs/`](docs/) | The guide and the benchmarks |
| [`bench/`](bench/) | Benchmarks against ASP.NET Core |
| [`AGENTS.md`](AGENTS.md) | Instructions for coding agents |

Install Blood 0.0.25 (it needs Clang 16+), then run `blood test`.

## The Garlic family

Garlic is a set of libraries for [Blood](https://github.com/anomalyco/blood). Each lives in its own repository and works on its own; together they cover a web service from the HTTP request to the database.

| Repository | What it is | Packages |
|---|---|---|
| **[garlic-api](https://github.com/garlic-blood/garlic-api)** | Validation, authentication, authorization, hardening, caching, OpenAPI, health checks and hosting for `@derive(http.Api)` services | `garlic.stack`, `garlic.auth`, `garlic.validation`, `garlic.web` and more |
| [garlic-orm](https://github.com/garlic-blood/garlic-orm) | Typed models, a query builder, relations, migrations generated from the models, checked SQL, and a PostgreSQL driver | `garlic.orm`, `garlic.orm.web`, `garlic.pg`, `garlic.pg.sql` |

For MCP servers and clients, use [bloody-mcp](https://github.com/dbettin/bloody-mcp) (`bloody_mcp`). It replaces garlic-mcp, which is archived.

## Issues and license

Bug reports and ideas are welcome in [issues](https://github.com/garlic-blood/garlic-api/issues). Report security problems [privately](.github/SECURITY.md).

garlic-api is [MIT licensed](LICENSE).
