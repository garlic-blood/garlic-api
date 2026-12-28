# Plasma

Web APIs for [Blood](https://github.com/anomalyco/blood), in the style of ASP.NET Core minimal APIs in .NET 11, with a few ideas from Effect's [`@effect/platform`](https://effect.website) HttpApi. Plasma is a codename.

Routing, parameter binding, typed results and route groups come from Blood's `@derive(http.Api)`. Plasma adds the rest: request validation, JWT and API-key authentication, authorization policies, hardening, caching, OpenAPI, health checks and observability. Each part is its own package, wired with Blood layers and `provide` instead of a dependency injection container. The [MCP SDK](../README.md)'s HTTP transport uses the same authentication and hosting, so one server can serve a REST API and an MCP endpoint behind one set of layers.

## Packages

- **`plasma.stack`**: `serve_api_on` serves an API inside every default layer, in a fixed order with secure defaults.
- **`plasma.validation`**: `@derive(plasma.validation.Validate)` rules on fields, which also become JSON Schema, and `Validated`, which checks every body before its handler runs.
- **`plasma.auth`**: `Authenticator` (JWT bearer, API keys, and several named schemes on one API), `CurrentUser`, and OAuth protected resource metadata (RFC 9728).
- **`plasma.authz`**: policies, endpoint rules from `@plasma.authz.require`, and the `Authorize` layer.
- **`plasma.jose`** and **`plasma.jwks`**: RSA, ECDSA and EdDSA tokens, JWK Sets, and keys fetched from an identity provider.
- **`plasma.harden`**: security headers, CORS, allowed hosts, forwarded headers, HTTPS redirection, rate limits and request timeouts.
- **`plasma.cache`**: `HybridCache`, output caching, `Cache-Control` rules and `ETag`s.
- **`plasma.openapi`**: OpenAPI 3.2 documents (or 3.1, for older tools), with schemas from your types, event streams, and security from your rules.
- **`plasma.config`**: typed settings from a file, environment variables and flags, validated at startup, with secrets that never show.
- **`plasma.versioning`**: API versions composed from contracts, read from the URL, a header, the query or the media type, with deprecation headers and one OpenAPI document per version.
- **`plasma.sse`**: typed Server-Sent Events results, with event ids, `Last-Event-ID` resumption and `retry`, on every thread.
- **`plasma.health`**, **`plasma.observe`** and **`plasma.compress`**: health probes, request logs, traces and metrics, and compression.
- **`plasma.host`**: several HTTP surfaces on one server, and one thread per core.
- **`plasma.core`** and **`plasma.results`**: the caller (`Principal`) and the `NotFound`, `BadRequest`, `Forbidden` and `Conflict` results.
- **`plasma.forms`** and **`plasma.web`**: uploads, and HTML pages with [blood-web](https://github.com/anomalyco/blood-web). For databases, `plasma.orm` ships with [blood-orm](https://github.com/dbettin/blood-orm).

## Installation

Plasma isn't tagged yet, so it isn't installable from Git on its own. In this repository the workspace already lists every package; name the ones you use in `package.blood`:

```rust
deps: [
    Dep { name: "plasma.core" }
    Dep { name: "plasma.stack", caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
    Dep { name: "plasma.validation", caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
    // ... one line per plasma package
    Dep { name: "http", source: .Blood, caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
]
```

## Getting started

### An API

A service with `@derive(http.Api)` is the API. Attributes mark public routes and require policies, and derives turn them into authorization rules and validation:

```rust
namespace notes

@derive(std.Json, plasma.validation.Validate)
pub struct NewNote {
    @plasma.validation.Validate(required: true, max_length: 200)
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

impl plasma.authz.PolicyType for Writer {
    fn policy() -> plasma.authz.Policy { plasma.authz.Policy.named("writer").require_scope(["notes:write"]) }
}

@derive(http.Api, plasma.authz.Authorization, plasma.validation.Validated)
@http.Api(prefix: "/api")
pub service Notes {
    @http.get(path: "/hello", public: true)
    fn hello() -> str

    @http.get(path: "/notes/{id}")
    fn get(id: u64) -> Note fails { plasma.results.NotFound }

    @http.post(path: "/notes", status: 201)
    @plasma.authz.require(policy: Writer)
    fn create(input: NewNote) -> Note fails { http.Answered }
}
```

Every route without `public: true` needs a signed-in caller. The return type and the `fails` row are the typed results: `get` answers `200` with a `Note` or `404`, and `create` answers `400` with every field that broke a rule.

### Handlers

A layer implements the service. `NotesApp` hands each request the caller that `Authorize` found and checks bodies in front of the handlers:

```rust
pub layer NotesLive: Notes needs { plasma.auth.CurrentUser } {
    fn hello() -> str { "hello" }
    fn get(id: u64) -> Note fails { plasma.results.NotFound } { fail plasma.results.NotFound {} }
    fn create(input: NewNote) -> Note fails { http.Answered } { Note { id: 1, text: input.text.clone() } }
}

pub layer NotesApp: http.App needs { plasma.authz.Caller, plasma.validation.Messages } {
    fn routes(mut b: http.RouterBuilder) fails { http.RouteConflict } {
        let _ = Notes.Http.Routes.register(mut b, 0)?
    }
    fn handle(mut req: http.Request) -> http.Response {
        provide { plasma.auth.CurrentUser.Of(plasma.authz.Caller.find()), NotesLive, Notes.Validated, Notes.Http.App } { http.App.handle(mut req) }
    }
}
```

### Serving it

`plasma.stack.serve_api_on` serves the app inside the default layers. The defaults include security headers, loopback-only hosts, 30-second timeouts, compression, `ETag`s, `/health/live` and `/health/ready`, and a request log. Services every thread shares go around `plasma.host.serve_parallel`, and each thread builds its own pipeline:

```rust
fn shard(listener: std.os.Fd) needs { plasma.validation.Messages, plasma.auth.Authenticator, plasma.harden.ClientInfo, plasma.harden.RateLimitStore, plasma.observe.HttpMetrics, std.sys.Net, std.sys.Poll, std.sys.Clock } fails { std.sys.IoError } {
    let api: plasma.stack.ApiOptions = plasma.stack.ApiOptions { contract: Notes.Http.contract(), authorization: Notes.authorization() }
    provide {
        std.Log.Null, plasma.observe.TaggedLog, plasma.health.HealthChecks.None, plasma.authz.Caller.Slot,
        NotesApp, http.Exchange.FromApp, http.SseHub.None, http.Ticker.None,
    } {
        plasma.stack.serve_api_on(listener, api)?
    }
}

pub fn main() -> u8 needs { std.sys.Env, std.sys.Stdio, std.sys.Net, std.sys.Poll, std.sys.Clock } {
    let .Some(secret) = std.sys.Env.var("NOTES_JWT_SECRET") else { return 2 }
    let served: Result<(), str> = try {
        let key: jwt.VerifyingKey = jwt.VerifyingKey.hs256(std.bytes.of_str(secret))?
        let bearer = plasma.auth.JwtBearerOptions { issuer: "https://login.example.com", audience: "notes" }
        provide {
            std.tasks.PoolTasks, plasma.validation.Messages.English,
            plasma.auth.Authenticator.JwtBearer(move key, bearer),
            plasma.harden.Peer.Unknown, plasma.harden.ClientInfo.Direct,
            plasma.harden.RateLimitStore.Memory(plasma.harden.RateLimitOptions {}),
            plasma.observe.HttpMetrics.Memory(plasma.observe.HttpMetricsOptions {}),
        } {
            plasma.host.serve_parallel(8080, std.tasks.Tasks.width()) { listener => try shard(listener) }?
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

### Testing it

`http.TestServer` runs the same layers without a socket:

```rust
test "anyone says hello, writing needs a token, and bodies are validated" {
    let key: jwt.VerifyingKey = jwt.VerifyingKey.hs256(std.bytes.of_str(SECRET))?
    provide {
        std.sys.Clock.Fixed, plasma.validation.Messages.English,
        plasma.auth.Authenticator.JwtBearer(move key, bearer), plasma.authz.Caller.Slot,
        NotesApp, http.Exchange.FromApp,
        plasma.authz.Authorize(Notes.Http.contract(), Notes.authorization()),
    } {
        let srv: http.TestServer = http.TestServer.new()?
        assert srv.get("/api/hello").body_text()? == "hello"
        assert srv.call(http.TestReq.post("/api/notes").body_json("{\"text\":\"hi\"}")).status == 401
        assert srv.call(http.TestReq.post("/api/notes").bearer(token).body_json("{\"text\":\"\"}")).status == 400
        assert srv.call(http.TestReq.post("/api/notes").bearer(token).body_json("{\"text\":\"hi\"}")).status == 201
    }
}
```

## Examples

- [`examples/todo_api`](../examples/todo_api): a complete to-do API with every package above, its OpenAPI document, rate limits, caching, metrics for admins, and tests on real sockets.
- [`examples/shared_server`](../examples/shared_server): the REST API and an MCP endpoint on one port.
- [`examples/bench_server`](../examples/bench_server): the server behind the [benchmarks](../docs/benchmarks.md).

## Documentation

[docs/plasma.md](../docs/plasma.md) covers each package, with what it maps to in .NET:

- [Defining endpoints](../docs/plasma.md#defining-endpoints) and [validation](../docs/plasma.md#validation)
- [Authentication and authorization](../docs/plasma.md#authentication-and-authorization), including keys from an identity provider
- [Hardening](../docs/plasma.md#hardening): proxies, rate limits, timeouts and CORS
- [Caching](../docs/plasma.md#caching) and [OpenAPI](../docs/plasma.md#openapi)
- [Putting it together](../docs/plasma.md#putting-it-together): the default stack and its order
- [One server for an API and MCP](../docs/plasma.md#one-server-for-an-api-and-mcp) and [every core](../docs/plasma.md#every-core)
- [Not yet ported](../docs/plasma.md#not-yet-ported)
