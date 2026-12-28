# Plasma: web APIs and MCP on one stack

Plasma (a codename) brings the conventions of ASP.NET Core minimal APIs in .NET 11 to Blood, with a few ideas from Effect's `@effect/platform` HttpApi: request validation, authentication, authorization and response hardening. Routing, parameter binding, typed results, route groups and OpenAPI already come from Blood's `@derive(http.Api)`, so plasma adds what it lacks and doesn't wrap it. The MCP SDK's HTTP transport, `mcp.http`, uses the same authentication, origin check and hosting, so one set of layers protects a REST API and an MCP endpoint.

| Package | What it holds |
|---|---|
| `plasma.core` | `Principal`, the authenticated caller. It has no dependencies, so `mcp.Context` carries it too. |
| `plasma.results` | `NotFound`, `BadRequest`, `Forbidden` and `Conflict` error results. |
| `plasma.validation` | The `Validate` trait, `Errors` rules and validation problem responses. |
| `plasma.auth` | `Authenticator` (JWT bearer, API keys), `CurrentUser`, and OAuth protected resource metadata (RFC 9728). |
| `plasma.jose` | RS256, RS384, PS256, PS384, ES256 (P-256), ES384 (P-384) and EdDSA token verification, JWK Sets, and the `JwtKeys` key source. It can't reach the network. |
| `plasma.jwks` | Key sources that fetch an identity provider's keys, by JWK Set URL or OpenID Connect discovery, with caching. The only authentication package that reaches the network. |
| `plasma.authz` | Policies, endpoint rules and the `Authorize` middleware. |
| `plasma.harden` | `Cors`, `SecurityHeaders`, the loopback origin check, forwarded headers, host filtering, HTTPS redirection, rate limiting and request timeouts. |
| `plasma.host` | `WithApp`, `serve` and `serve_parallel`, for several HTTP surfaces on one server and every core. |
| `plasma.stack` | `serve_api_on` and `ApiOptions`: every default layer below in one fixed order, with secure defaults. |
| `plasma.cache` | `HybridCache` with a local and a distributed tier (in memory or Redis), `OutputCache`, `ResponseCache` headers and `ConditionalRequests` (`ETag`, `304`). |
| `plasma.openapi` | OpenAPI 3.2 or 3.1 documents with JSON Schemas, event streams and security from the authorization rules, and the `Serve` layer. |
| `plasma.config` | Typed settings from layered sources (files, environment variables, flags) through a swappable `ConfigProvider`, validated at startup, with secrets that never show. |
| `plasma.versioning` | API versions composed from contracts, read from the URL, a header, the query or the media type, with deprecation headers and one OpenAPI document per version. |
| `plasma.sse` | Typed Server-Sent Events results, an event log for `Last-Event-ID` resumption, and the `Streams` layer. |
| `plasma.web` | HTML pages built with [blood-web](https://github.com/anomalyco/blood-web), their assets and WASM islands, and the same-origin check for form posts. |
| `plasma.orm` | The [`orm`](https://github.com/dbettin/blood-orm) package in an app: migrations at startup, a database readiness check, and problem answers for database failures. It lives in blood-orm. |

Services are wired with Blood layers and `provide`; there is no dependency injection container.

[`examples/todo_api`](../examples/todo_api) is a complete to-do API with tests.

## From .NET to Blood

| .NET 11 | Blood |
|---|---|
| `app.MapGet("/todos/{id}", ...)` | `@http.get(path: "/todos/{id}")` on an operation of a `@derive(http.Api)` service |
| `MapGroup("/api")` | `@http.Api(prefix: "/api")`, or `@http.mount` for a nested API |
| `TypedResults.Ok(todo)`, `Created(...)` | return `Todo`, or `http.With.created(todo).with_header("Location", ...)` |
| `TypedResults.ServerSentEvents<T>(...)` | `kind: .Sse` on the route and return `plasma.sse.Stream<T>`; publish with `stream.publish(event)` |
| `Results<Ok<Todo>, NotFound>` | `-> Todo fails { plasma.results.NotFound }`; `BadRequest`, `Forbidden` and `Conflict` exist too, and any type implementing `http.Status` works |
| `AddProblemDetails()` | errors are `application/problem+json` by default |
| `IConfiguration`, `Configure<T>(section)` and `ValidateOnStart()` | a settings struct deriving `std.Json` and `std.JsonSchema`, read with `plasma.config.load_valid<T>(section)` through a `plasma.config.ConfigProvider` layer |
| `AddApiVersioning()` and `NewVersionedApi()` (Asp.Versioning) | `plasma.versioning.Version.of(name, contract)` per version and the `plasma.versioning.ApiVersioning` layer |
| `MapOpenApi()` per version | `plasma.versioning.document(contract, version, ...)` for each, served through `ApiOptions.documents` |
| `AddValidation()` and DataAnnotations | `@derive(plasma.validation.Validate)` on the input type, and `@derive(http.Api, plasma.validation.Validated)` with `{T}.Validated` provided in front of the handlers |
| async validators (`AsyncValidationAttribute`) | add to `plasma.validation.Errors` from the handler, which can use any service |
| validation localization | provide your own `plasma.validation.Messages` layer |
| `AddJwtBearer(...)` with a signing key | `plasma.auth.Authenticator.JwtBearer(key, plasma.auth.JwtBearerOptions { issuer, audience })` |
| `AddJwtBearer(...)` with an `Authority` | `plasma.auth.Authenticator.JwtBearerKeys(options)` with `plasma.jwks.Discover(issuer, plasma.jwks.Options {})` and `plasma.jwks.KeyFetch.Https` |
| `AddAuthentication().AddJwtBearer("Entra", ...).AddApiKey(...)` | the first scheme's layer, then `plasma.auth.Authenticator.AlsoJwtBearer`, `AlsoJwtBearerKeys` or `AlsoApiKeys` for each other scheme, each named by its options' `scheme` |
| policy schemes (`ForwardDefaultSelector`) choosing by issuer | built in: an `Also` bearer scheme takes only tokens whose `iss` is its issuer |
| `policy.AuthenticationSchemes.Add("Bearer")` | `plasma.authz.Policy.named("admin").accept_schemes(["Bearer"])` |
| `AddAuthorization(o => o.AddPolicy(...))` | `plasma.authz.Policy.named("admin").require_role(["admin"])` |
| `[Authorize(Policy = "admin")]` | `@plasma.authz.require(policy: Admin)`, where `Admin` implements `plasma.authz.PolicyType` |
| `.RequireAuthorization("admin")` from configuration | `plasma.authz.require_operation("operation", "admin")` |
| `group.RequireAuthorization("admin")` | `plasma.authz.require_group("/api/admin", "admin")` |
| `.AllowAnonymous()` | `public: true` on the route, `@plasma.authz.anonymous`, or `plasma.authz.allow_anonymous("operation")` |
| `FallbackPolicy = RequireAuthenticatedUser()` | the default: `plasma.authz.Fallback.Authenticated` |
| `ClaimsPrincipal user` parameter | `needs { plasma.auth.CurrentUser }`, then `plasma.auth.CurrentUser.get()?` |
| `UseCors(...)` | `plasma.harden.Cors(http.CorsConfig { ... })` |
| `UseHsts()` and security headers | `plasma.harden.SecurityHeaders(plasma.harden.HeaderPolicy { ... })` |
| `AddOpenApi()` | `@derive(http.Api, plasma.openapi.Schemas)`, then `plasma.openapi.document(...)` |
| `MapOpenApi()` | `plasma.openapi.Serve(document, plasma.openapi.ServeOptions {})`, at `/openapi/v1.json` |
| `dotnet user-jwts create` | `todo_api token SUBJECT --scope ...` in the example |
| `UseForwardedHeaders(...)` | `plasma.harden.ClientInfo.Forwarded(plasma.harden.ForwardedOptions { trusted_proxies: [...] })` |
| `AllowedHosts` | `plasma.harden.AllowedHosts(["api.example.com"])` |
| `UseHttpsRedirection()` | `plasma.harden.HttpsRedirection(plasma.harden.HttpsRedirectOptions {})` |
| `AddRateLimiter(...)`, `.RequireRateLimiting("p")` | `plasma.harden.RateLimit(contract, plasma.harden.RateLimitOptions { ... })`, `plasma.harden.limit("operation", "p")` |
| `.DisableRateLimiting()` | `plasma.harden.no_limit("operation")` |
| `.WithRequestTimeout(...)` | `plasma.harden.RequestTimeouts(contract, ...)`, `plasma.harden.timeout("operation", ms)` |
| `AddHybridCache()`, `HybridCache.GetOrCreateAsync(...)` | `plasma.cache.HybridCache.Memory(options)`, then `plasma.cache.get_or_create(key, entry) { => ... }` |
| `RemoveAsync(key)`, `RemoveByTagAsync(tag)` | `plasma.cache.HybridCache.remove(key)`, `plasma.cache.HybridCache.remove_by_tag(tag)` |
| `IMemoryCache` | `plasma.cache.HybridCache` with `distributed: false`, or Blood's `cache.ShardedCache` directly |
| `IDistributedCache`, `AddStackExchangeRedisCache(...)` | `plasma.cache.DistributedCache`, `plasma.cache.DistributedCache.Redis(plasma.cache.RedisOptions { url })` |
| `AddOutputCache(...)`, `.CacheOutput("policy")` | `plasma.cache.OutputCache(contract, options)`, `plasma.cache.cache_output("operation", "policy")` |
| `IOutputCacheStore.EvictByTagAsync(tag)` | `plasma.cache.HybridCache.remove_by_tag(tag)` |
| `[ResponseCache(Duration = 60)]` | `plasma.cache.ResponseCache(contract, [plasma.cache.response_cache("operation", "public, max-age=60")])` |
| `UseResponseCaching()` | `plasma.cache.OutputCache` for the server's copy, `plasma.cache.ConditionalRequests` for `304`s |

## Defining endpoints

```rust
@derive(http.Api)
@http.Api(prefix: "/api")
pub service Todos {
    @http.get(path: "/health", public: true)
    fn health() -> str

    @http.get(path: "/todos/{id}")
    fn get(id: u64) -> Todo fails { plasma.results.NotFound, http.Answered }

    @http.post(path: "/todos", status: 201)
    fn create(input: NewTodo) -> http.With<Todo> fails { http.Answered }
}
```

A layer implementing `Todos` holds the handlers. `Todos.Http.contract()` describes every route; [OpenAPI](#openapi) turns it into a full document.

## Validation

Write the rules as field attributes, the way .NET uses DataAnnotations and Effect uses `Schema`:

```rust
@derive(std.Json, plasma.validation.Validate)
pub struct NewTodo {
    @plasma.validation.Validate(required: true, max_length: 100)
    pub title: str = "",
    @plasma.validation.Validate(max_items: 5, items_required: true, items_max_length: 20)
    pub tags: Vec<str> = [],
    @plasma.validation.Validate(url: true)
    pub link: str = "",
}
```

The derive turns the attributes into the type's JSON Schema, `NewTodo.json_schema()`, and implements `Validate` by checking each value against that same schema. Pass `types: [("NewTodo", NewTodo.json_schema())]` to [OpenAPI](#openapi) and the published document states exactly the rules the server enforces.

| Attribute | Applies to | .NET |
|---|---|---|
| `required: true` | text (not blank), `Option` (`Some`) | `[Required]` |
| `min_length`, `max_length` | text, in characters | `[StringLength]`, `[MinLength]`, `[MaxLength]` |
| `min`, `max` (both) | integers, inclusive | `[Range]` |
| `min_items`, `max_items` | lists | `[MinLength]`, `[MaxLength]` |
| `email: true`, `url: true` | text | `[EmailAddress]`, `[Url]` |
| `one_of: "low\|high"` | text | `[AllowedValues]` |
| `items_required`, `items_min_length`, `items_max_length` | lists of text, per item | rules on each element |

The derive refuses a rule on the wrong type, such as `max_length` on a number. Each rule records the same violation, and so the same message, as the `Errors` method of the same name. The type must derive `std.Json`, because values are checked in their JSON form. A field whose type also implements `Validate`, on its own, in an `Option` or in a `Vec`, is validated too, as .NET 10 validates nested objects, and its violations carry paths such as `address.city` and `lines[1].qty`. Its schema is a `$ref` to that type. A field whose type doesn't implement `Validate` isn't checked. For rules across fields, write `impl Validate` by hand.

By hand, a type lists its rules in `validate`. Each helper is named after the DataAnnotations attribute it replaces:

```rust
impl plasma.validation.Validate for NewTodo {
    fn validate(value: Self, mut e: plasma.validation.Errors) {
        e.required("title", value.title)
        e.length("title", value.title, 1, 100)
        e.url("link", value.link)
        e.nested("owner", value.owner)  // records owner.name, owner.email, ...
        e.each("items", value.items)    // records items[0].sku, ...
    }
}

// Lets `Validated` services check it; the derive writes this line for you.
impl plasma.validation.Validated for NewTodo {}
```

The other helpers are `required_some`, `min_length`, `max_length`, `count`, `range`, `range_u64`, `email`, `one_of`, and `fail` for a rule with its own message. As in .NET, empty text passes the length, email and URL checks; pair them with `required` to refuse it.

Derive `plasma.validation.Validated` on the service, and provide the `{T}.Validated` layer it emits right after the handlers. Each operation then validates every parameter whose type is `Validated`, which includes `@http.body`, `@http.form` and `@http.query_struct` inputs, before its handler runs. The handler never sees an invalid input, and the body is decoded only once:

```rust
@derive(http.Api, plasma.validation.Validated)
pub service Todos {
    @http.post(path: "/todos", status: 201)
    fn create(input: NewTodo) -> http.With<Todo> fails { http.Answered }
}

provide { plasma.auth.CurrentUser.Of(caller), TodosLive, Todos.Validated, Todos.Http.App } { http.App.handle(mut req) }
```

An operation with a validated parameter must declare `fails { http.Answered }`, which carries the `400`, or the derive refuses it. Leaving `Todos.Validated` out of the `provide` list isn't a compile error, because `Todos.Http.App` accepts any `Todos` layer, so test one invalid request through the whole app, as the to-do example does. A handler that still calls `plasma.validation.validate(input)?` itself just checks the same rules twice. Without the layer, call `validate(input)?` as the handler's first line. Either way, when a rule fails, the request gets the same answer as .NET's `HttpValidationProblemDetails`:

```json
{"type":"https://tools.ietf.org/html/rfc9110#section-15.5.1","title":"One or more validation errors occurred.","status":400,
 "errors":{"title":["The title field is required."],"link":["The link field is not a valid fully-qualified http or https URL."]}}
```

For a rule that needs a service, such as checking that an email isn't taken, build the `Errors` yourself and call `check`:

```rust
let e: plasma.validation.Errors = plasma.validation.Errors.new()
input.validate(mut e)
if Users.exists(input.email) { e.fail("email", "That email is already registered.") }
e.check()?
```

Messages come from the `plasma.validation.Messages` service. Provide `plasma.validation.Messages.English`, or a layer of your own to translate them; `plasma.validation.english_message` gives the English text for rules you don't translate.

## Uploads

`plasma.forms` reads `multipart/form-data` bodies, .NET's `IFormFile` and `IFormCollection`. Take the request and call `plasma.forms.read`:

```rust
@http.post(path: "/avatars", max_body: 2_097_152)
@http.request(req)
fn upload(req: http.Request) -> Avatar fails { http.Answered }

fn upload(req: http.Request) -> Avatar fails { http.Answered } {
    let form: plasma.forms.MultipartForm = plasma.forms.read(req)?
    let .Some(photo) = form.file("photo") else { fail plasma.forms.missing("photo") }
    ...
}
```

`form.field(name)` and `form.field_values(name)` read text fields, and `form.file(name)` and `form.files` read `plasma.forms.FormFile`s, each with `name`, `file_name`, `content_type` and `data`. `file_name` loses any directory part a client sends, but stays untrusted, like `content_type`. The route's body limit caps the whole upload, and `plasma.forms.Limits` caps what's inside it, as .NET's `FormOptions` does: 128 parts, 16 files, 8 MiB per file, 64 KiB per text field and 16 KiB of headers per part. A body that isn't `multipart/form-data` gets `415`, one past a limit `413`, and a malformed one `400`, all as problems. The whole upload is held in memory. The OpenAPI document doesn't describe multipart bodies yet.

## Error answers

`plasma.results.Problems(plasma.results.ProblemOptions {})` is the one place that shapes every `4xx` and `5xx` answer, .NET's `AddProblemDetails` with `UseStatusCodePages`. A bodiless or plain-text error answer, such as the router's `404` and `405`, becomes an RFC 9457 problem for its status, and keeps its headers. Every problem gets `instance`, the request's path, and `traceId`, the trace id of its `traceparent`, which matches the request's log line and span. A `plasma.results.ProblemExtensions` layer adds members of the app's own, as .NET's `CustomizeProblemDetails` does. Members a problem already has, such as a validation problem's `errors`, are kept. Answers with JSON or HTML bodies pass through. Provide it after `Authorize` and the rate limits, so their refusals are shaped too.

## Authentication and authorization

`plasma.authz.Authorize(contract, options)` is `http.Exchange` middleware. For each request that matches a route, it authenticates the caller once and answers `401` or `403` from the request head, before the body is read. Requests that match no route still get their `404` or `405`. It finds each request's requirement by the route id `http` gives the request, and refuses to start when the contract describes routes the server doesn't serve.

Endpoints need a signed-in caller unless they're marked `public: true` or `@plasma.authz.anonymous`, so a new endpoint that nobody remembered to protect fails closed. Policies stack on top. A policy is a type, and attributes name it, so a misspelled policy doesn't compile:

```rust
/// Writing to-dos needs the `todos:write` scope.
@derive(Copy)
pub struct TodosWrite {}

impl plasma.authz.PolicyType for TodosWrite {
    fn policy() -> plasma.authz.Policy { plasma.authz.Policy.named("todos.write").require_scope(["todos:write"]) }
}

@derive(http.Api, plasma.authz.Authorization)
@http.Api(prefix: "/api")
pub service Todos {
    @http.post(path: "/todos", status: 201)
    @plasma.authz.require(policy: TodosWrite)
    fn create(input: NewTodo) -> http.With<Todo> fails { http.Answered }
    // ...
}
```

`@derive(plasma.authz.Authorization)` emits `Todos.authorization()`, the `plasma.authz.AuthorizationOptions` to pass to `Authorize`. Write `policy:` before the type: a bare `@plasma.authz.require(TodosWrite)` reaches the deriver as an unchecked name, so it refuses it. `@plasma.authz.require` on the service covers each of its own operations, and an operation's own attribute adds a second policy; for more, write one policy type that combines them. An operation can't be both `@plasma.authz.anonymous` and `@plasma.authz.require`, and `public: true` with `@plasma.authz.require` doesn't compile either.

Policies that come from configuration go in the same options as values: push a `Policy` onto `policies`, and a rule such as `plasma.authz.require_operation("create", "todos.write")` or `plasma.authz.require_group("/api/admin", "admin")` onto `rules`. A policy can require roles (any one of them), scopes (all of them) and claims. A rule that names an operation, group or policy that doesn't exist, or two different policies with one name, stops the server from starting with `plasma.authz.ConfigError`, as .NET throws for an unknown policy. A group covers its path and the paths below it on a segment boundary: `/api/admin` covers `/api/admin/users`, not `/api/administrators`.

A caller refused only for missing scopes, with a bearer token, gets `WWW-Authenticate: Bearer error="insufficient_scope", scope="todos:write"` with the endpoint's scopes (RFC 6750), so the client knows what to ask its authorization server for. A refusal for a role or claim is a bare `403`.

### The plan is reviewable

`plasma.authz.Plan.compile(contract, options)?.report()` lists every endpoint with what it requires, and `plasma.authz.assert_plan` checks it in a test, so a change that opens an endpoint or loosens a policy changes the test too:

```rust
test "the authorization plan" {
    plasma.authz.assert_plan(Todos.Http.contract(), authorization(), "GET     /api/admin/stats admin (roles: admin; schemes: Bearer)
GET     /api/health      anonymous
GET     /api/todos       authenticated
POST    /api/todos       todos.write (scopes: todos:write)
DELETE  /api/todos/{id}  todos.write (scopes: todos:write)
GET     /api/todos/{id}  authenticated
")?
}
```

Three authentication schemes ship:

- `plasma.auth.Authenticator.JwtBearer(key, options)` checks an HMAC or Ed25519 signature with Blood's `jwt` package and accepts only the key's own algorithm, so `alg: none` and algorithm-confusion tokens fail.
- `plasma.auth.Authenticator.JwtBearerKeys(options)` checks RS256, RS384, PS256, PS384, ES256, ES384 and EdDSA signatures, the algorithms identity providers such as Entra ID, Auth0, Okta and Keycloak sign with. The token's `kid` picks a key from a `plasma.jose.JwtKeys` source, and each key accepts only its own algorithm. Tokens are held to the same `jwt.Limits` as `JwtBearer` holds its tokens to, on header and payload size, header and payload fields, and `aud` entries, and one past a limit gets the same `401 invalid_token`.
- `plasma.auth.Authenticator.ApiKeys(options)` reads `X-API-Key` and compares SHA-256 digests in constant time against every known key. It hashes the keys once, when the layer is provided, and keeps only the digests. A missing or unknown key gets `WWW-Authenticate: ApiKey header="X-API-Key"`.

Both JWT schemes require `exp`, the configured `iss` and `aud`, and a non-empty `sub`, and allow 60 seconds of clock skew. A token without `sub` is refused, since the caller's identity rests on it. Set `token_type: .Some("at+jwt")` to also require that header (RFC 9068, compared without case or an `application/` prefix), so an ID token, which can share the issuer, audience and keys, is refused. Turn it on only when your issuer types its access tokens that way: Entra ID and Google don't, which is why it's off by default. The to-do example turns it on. Roles come from the `roles` claim, scopes from `scope` (space-separated) or `scp`, and other claims are kept on the principal, except `iss` and `sub`, which are `Principal.issuer` and `subject`, and `aud`, `exp`, `nbf` and `iat`, which were already checked: strings as their text, and numbers, booleans and objects as their JSON text, so `email_verified: true` becomes `("email_verified", "true")`. A refused token gets `WWW-Authenticate: Bearer error="invalid_token"`, and the reason it failed stays on the server.

A subject is only unique within its scheme and issuer. `Principal.issuer` holds the token's `iss`, and `Principal.id()` combines scheme, issuer and subject, such as `["Bearer","https://login.example.com","ada"]`. Key anything a caller owns on `id()`, not `subject`: an API key named `ada` and a token whose `sub` is `ada` are different callers.

### Several schemes on one API

Each scheme has a name: `JwtBearerOptions.scheme` defaults to `"Bearer"` and `ApiKeyOptions.scheme` to `"ApiKey"`. To accept more than one, provide the first scheme's layer, then an `Also` layer for each other scheme: `AlsoJwtBearer`, `AlsoJwtBearerKeys` or `AlsoApiKeys`. The to-do example takes a person's token and an automation key:

```rust
provide {
    plasma.auth.Authenticator.JwtBearer(move key, bearer_options()),
    plasma.auth.Authenticator.AlsoApiKeys(api_keys(api_key)),
    // ...
} { ... }
```

An `Also` layer is tried before the schemes provided before it, and passes on every request it doesn't recognize. An API key scheme recognizes its header. A bearer scheme recognizes a bearer token, and an `Also` bearer scheme only one whose unverified `iss` is its issuer, so two identity providers can share an API, each with its own `plasma.jose.JwtKeys` provided before its layer. The first scheme that recognizes a credential decides. A credential it recognizes and then refuses answers `401` there and isn't tried by the others, so a wrong API key next to a valid token is refused. A bearer token from an issuer no scheme takes is refused too, rather than treated as anonymous.

`Policy.accept_schemes(["Bearer"])` limits a policy's endpoints to some schemes, as `AuthenticationSchemes` on a .NET policy does. Rules attach it to an endpoint or a route group like any policy. The to-do example's `Admin` policy accepts only `Bearer`, so an API key can't administer the API whatever roles it carries. On those endpoints, a caller or failure from another scheme counts as no credentials. `Authorize` refuses to start when a policy names a scheme the `Authenticator` doesn't have, or when two policies on one endpoint accept no scheme in common, and the plan report shows each policy's schemes.

A `401` carries one `WWW-Authenticate` challenge for each scheme the endpoint accepts, in the order they're tried, such as `ApiKey header="X-API-Key"` and then `Bearer`. Bearer schemes share one challenge, which becomes `Bearer error="invalid_token"` when one of them refused the token. The OpenAPI document lists only an operation's accepted schemes under `security`, by their scheme names, so name the entries of `Options.security` as the `Authenticator` names them. For MCP, set `ProtectedResource.schemes`. A `401` then adds the other accepted schemes' challenges after the RFC 9728 `Bearer` one. When `authorization_servers` is empty, the metadata lists the issuers of the accepted bearer schemes.

Each request is still authenticated once, and `Principal.id()` still names the scheme and issuer, so callers from different schemes never share what they own. With one scheme, nothing changes: a request costs what it did. With a second scheme, an API key request costs about 0.4 µs more than a public one in the test server, and a `401` about 0.5 µs more than with one scheme.

### Keys from an identity provider

`plasma.jwks.Discover(issuer, options)` reads the provider's OpenID Connect discovery document, then the JWK Set its `jwks_uri` names. `plasma.jwks.Fetch(url, options)` reads a JWK Set URL directly, and `plasma.jose.JwtKeys.Static(plasma.jose.jwk_set(text)?)` uses keys read at startup. The remote sources cache keys for an hour (`max_age_secs`), fetch again when a token names a `kid` they don't know, and never fetch more often than every five minutes (`min_refetch_secs`), so tokens with made-up `kid`s can't turn requests into fetches. A failed fetch keeps the last keys that worked.

```rust
let bearer = plasma.auth.JwtBearerOptions { issuer: "https://login.example.com", audience: "api://todo" }
provide {
    plasma.jwks.KeyFetch.Https,
    plasma.jwks.Discover("https://login.example.com", plasma.jwks.Options {}),
    plasma.auth.Authenticator.JwtBearerKeys(bearer),
    // ...
} { http.serve_exchange(port)? }
```

Package capabilities draw the line between verifying and fetching. `plasma.jose` verifies signatures and declares only `.Fs`, which Blood's `tls` package needs for trust stores, so it provably makes no network calls. Only `plasma.jwks` declares `.Net`. Header parameters that point at keys (`jku`, `x5u`, `jwk`, `x5c`) are ignored, so a token can't choose the key that verifies it.

### The caller as a service

Effect's security middleware declares `provides: CurrentUser`, and handlers read the caller from their context. `plasma.auth.CurrentUser` does the same: handlers declare `needs { plasma.auth.CurrentUser }` and call `plasma.auth.CurrentUser.get()?`, which fails with `401` only on endpoints anonymous callers may reach.

Blood wires a layer's services once, where the layer is provided, so a middleware can't slip a value into handlers that are already wired. Instead `Authorize` puts the caller it authenticated in `plasma.authz.Caller`, a service provided once with `plasma.authz.Caller.Slot`, and the app provides its handler layer per request, next to that caller, the way `@http.mount` does:

```rust
pub layer TodosApp: http.App needs { TodoStore, plasma.authz.Caller, plasma.validation.Messages } {
    fn routes(mut b: http.RouterBuilder) fails { http.RouteConflict } {
        let _ = Todos.Http.Routes.register(mut b, 0)?
    }
    fn handle(mut req: http.Request) -> http.Response {
        let caller: Option<plasma.core.Principal> = plasma.authz.Caller.find()
        provide { plasma.auth.CurrentUser.Of(caller), TodosLive, Todos.Http.App } { http.App.handle(mut req) }
    }
}
```

`TodoStore` stays shared because it's provided outside. Each request is authenticated once, by `Authorize`, so a token can't pass the check and then expire before the handler reads it, and introspection or a remote key fetch isn't repeated. `Authorize` doesn't authenticate on endpoints anonymous callers may reach, so there `Caller.find()` is `.None`. A handler that wants an optional caller on a public route can take `@http.request(req)` and call `plasma.auth.user_opt(req)`.

The example keys each to-do on the caller's `id()` to keep each person's to-dos private, answering `404` for anyone else's so ids can't be probed.

## Hardening

- `plasma.harden.Cors(config)` answers preflights and adds CORS headers to every answer, including refusals. It grants nothing until `allow_origins` lists an origin, and it never reflects `*` together with credentials. For a policy per endpoint, or exposed response headers, use `CorsPolicies` (below).
- `plasma.harden.SecurityHeaders(policy)` adds `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Content-Security-Policy: default-src 'none'; frame-ancestors 'none'`, `Referrer-Policy: no-referrer`, `Cache-Control: no-store` and `Cross-Origin-Resource-Policy: same-origin` to every answer that doesn't set them, `404`s included. Set `strict_transport_security` when the API is served over HTTPS.
- `http` already limits request heads to 8 KiB and bodies to 1 MiB, and `@http.post(..., max_body: N)` sets a tighter limit per route.

### Behind a proxy

Blood's `http` doesn't tell middleware the connection's remote address or whether it is TLS, so the program states them with a `plasma.harden.Peer` layer. `Peer.Fixed("127.0.0.1", false)` fits a server that listens on loopback, as `http.ServeOptions` does by default, behind a proxy on the same host. `Peer.Unknown` trusts no forwarded header.

`plasma.harden.ClientInfo` answers who sent a request: `ClientInfo.Direct` without a proxy, or `ClientInfo.Forwarded(options)` behind one. `Forwarded` believes `X-Forwarded-For`, `-Proto` and `-Host` (or RFC 7239 `Forwarded`, when `header: .Forwarded`) only from `trusted_proxies`, steps back through at most `forward_limit` of them, and stops at the first address that isn't trusted, so a client can't pick its own address. It takes the host only with `forward_host`. Handlers can call `plasma.harden.ClientInfo.of(req)` too.

- `plasma.harden.AllowedHosts(hosts)` answers `400` to every request whose host isn't listed, routed or not. `"*.example.com"` covers subdomains, and ports don't count. A request without a host is refused.
- `plasma.harden.HttpsRedirection(options)` answers plain `http` with a `307` to the same URL over `https`. Behind a TLS-terminating proxy it needs `ClientInfo.Forwarded`, or every request looks like `http`. A proxy that sends only `X-Forwarded-Proto` is enough. `enabled: false` turns it off without changing the stack; `todo_api serve --https-redirect` turns it on.

### Rate limits and timeouts

Rules name endpoints the way authorization rules do, by operation or by route group, and a name the API doesn't have stops the server from starting.

```rust
plasma.harden.RateLimitOptions {
    policies: [
        plasma.harden.RateLimitPolicy { name: "per-client", permits: 100, window_ms: 60_000 },
        plasma.harden.RateLimitPolicy { name: "writes", permits: 10, window_ms: 60_000, partition: .Principal },
    ],
    rules: [plasma.harden.limit("create", "writes"), plasma.harden.no_limit("health")],
    global: "per-client",
}
```

- `plasma.harden.RateLimitStore.Memory(options)` keeps the counters. It is shareable: provide it once around `plasma.host.serve_parallel`, so every thread counts against the same limits rather than each thread allowing the full limit.
- `plasma.harden.RateLimit(contract, options)` counts each request against the global policy, routed or not, and its endpoint's policies, on Blood's `ratelimit` token buckets. A policy allows `permits` at once and one more every `window_ms / permits`. It counts by client address (IPv6 by `/64`) or by authenticated caller. When a policy has nothing left it answers `429` with `Retry-After` set to the whole seconds until it admits the request again. Browser scripts can read `Retry-After` only when a `CorsPolicies` policy exposes it.
- `plasma.harden.RequestTimeouts(contract, plasma.harden.TimeoutOptions { rules: [plasma.harden.timeout("export", 5_000)] })` answers `504` when the time from the request head arriving to the handler returning passes its endpoint's timeout. Handlers can't be cancelled, so a slow handler finishes its work and only its reply is dropped. Streamed answers are left alone once they start.

### CORS per endpoint

`plasma.harden.CorsPolicies(contract, options)` replaces `Cors` when endpoints need different policies, .NET's `AddPolicy`, `RequireCors` and `DisableCors`. Rules name endpoints by operation or group, as rate-limit rules do. A preflight gets the policy of the endpoint it asks about, by path and `Access-Control-Request-Method`. Each policy can list `expose_headers`, .NET's `WithExposedHeaders`, so scripts can read `Retry-After`, `Location` or `ETag`:

```rust
plasma.harden.CorsOptions {
    policies: [
        plasma.harden.CorsPolicy { name: "app", config: http.CorsConfig { allow_origins: ["https://app.example.com"] }, expose_headers: ["Retry-After", "Location"] },
        plasma.harden.CorsPolicy { name: "open", config: http.CorsConfig { allow_origins: ["*"], allow_methods: "GET" } },
    ],
    rules: [plasma.harden.cors_group("/api/public", "open"), plasma.harden.no_cors("stats")],
    default: "app",
}
```

### Endpoint filters

`plasma.harden.Filters(contract, rules)` runs named filters around chosen handlers, .NET's `AddEndpointFilter`. One `plasma.harden.EndpointFilters` layer holds the app's filters: `before` sees the request, body included, and may answer in the handler's place, and `after` may change the answer. `plasma.harden.filter("create", "audit")` attaches a filter to an operation, and `filter_group("/api/admin", "audit")` to a group. Group filters run before an operation's own, shorter groups first, and `after` runs in reverse. A rule naming a filter `names()` doesn't list stops the server from starting.

## Operations

### Request logs and traces

`plasma.observe.RequestLog(plasma.observe.RequestLogOptions {})` writes one line per request to `std.Log`, such as `GET /api/todos/7 200 in 1.250 ms`, and wraps the request in a span named after its route, `GET /api/todos/{id}`, with OpenTelemetry's HTTP attributes (`http.request.method`, `url.path`, `http.route`, `http.response.status_code`). A request with a `traceparent` header continues the caller's trace. The line carries the span's context, so a backend links them. `5xx` answers are logged at `Error` and their span marked failed. Paths go out without their query, and only headers listed in `request_headers` are recorded, never `Authorization`, `Cookie` or `X-API-Key`. Provide it last, outside every other layer, so refusals from `Authorize` and the rate limits are logged too, and put a `log` layer beneath it: `log.Stderr` for text or JSON lines, or `log.otlp.Exporter` for an OpenTelemetry collector. `log.Stderr` prints a span's start and end as lines of their own, so with it set `spans: false` for one line per request, as the to-do example does; the line still carries the caller's trace id.

`plasma.observe.TaggedLog` ties every other line written while a handler runs to its request, whoever writes it: the handler, the app's services, or a library such as `sql.SlowLog`. It wraps the app's `std.Log`, so nothing that logs needs to know about requests. A line without a span context gets the request's span (or the caller's trace when `spans` is off), with `http.request.method` and `http.route` in front of its own fields, and a span opened without a parent becomes a child of the request's span. `RequestLog` tells it which request is running through `plasma.observe.RequestContext`, so `RequestLog` and `plasma.stack.serve_api_on` need that service. Provide `TaggedLog` in each shard, above the log sink, since it holds the request its thread is handling, as `Caller.Slot` holds the caller. An app that doesn't tag its lines provides `plasma.observe.RequestContext.None` instead. Lines written outside a handler pass through unchanged, as do lines from an SSE stream or a body that keeps running after the handler returns.

```blood
provide { std.Log.Null, log.Stderr(log.Stderr.Config {}), plasma.observe.TaggedLog, plasma.authz.Caller.Slot, TodosApp, ... } {
    plasma.stack.serve_api_on(listener, api)?
}
// In a handler: std.Log.info("created", [std.log.Field.Uint("id", id)])
// prints the request's trace with http.request.method=POST http.route=/api/todos id=7.
```

`plasma.observe.RequestMetrics` times every request into `http_server_request_duration_seconds`, OpenTelemetry's `http.server.request.duration` histogram, labeled by method, route pattern and status, with .NET's buckets from 5 ms to 10 s. Unmatched paths share an empty route, so scanners can't add series. It records into `HttpMetrics`, which, like `RateLimitStore`, is provided once around `serve_parallel` so every thread shares it. `HttpMetrics.Registry(move registry.share(), plasma.observe.HttpMetricsOptions {})` takes a `metrics.Registry`, so the app's own counters and gauges go in the same registry. `plasma.observe.ServeMetrics("/metrics")` answers Prometheus scrapes from the request head, the way `MapPrometheusScrapingEndpoint` does. Provide `RequestMetrics` inside `RequestLog` and outside `Authorize` and the rate limits so their refusals count, and `ServeMetrics` outside `RequestMetrics` so scrapes don't. `ServeMetrics` is open to anyone who reaches the server, since `Authorize` only guards the API's routes, so use it on a port that isn't public. To put metrics behind a policy, serve `plasma.observe.metrics_response()` from an endpoint instead, as the to-do example does at `GET /api/admin/metrics` for the `admin` role:

```blood
let registry: metrics.Registry = metrics.Registry.new()
defer registry.close()
provide { plasma.observe.HttpMetrics.Registry(move registry.share(), plasma.observe.HttpMetricsOptions {}) } {
    plasma.host.serve_parallel(port, std.tasks.Tasks.width()) { listener => try serve_shard(listener) }?
}

// Each shard's stack: ...the app, Authorize and rate limits, then
//     plasma.observe.RequestMetrics,
//     plasma.observe.ServeMetrics("/metrics"),
//     plasma.observe.RequestLog(plasma.observe.RequestLogOptions {}),
// around plasma.host.serve_on(listener).
```

### Health checks

`plasma.health.Health(plasma.health.HealthOptions {})` answers `/health/live` and `/health/ready` from the request head, before authentication and routing, .NET's `MapHealthChecks`. Liveness answers `200` while the process serves. Readiness runs the app's `plasma.health.HealthChecks` and answers `503` when one is unhealthy, `200` when all are healthy or degraded. Bodies are `{"status":"Healthy"}` and its peers, and `details: true` adds each check's name, status and description. Provide it after `Authorize` and the rate limits, so probes need no credentials and aren't counted.

### Compression

`plasma.compress.ResponseCompression(plasma.compress.CompressionOptions {})` gzips or deflates answers of compressible types over 1 KiB for clients that accept it, adds `Vary: Accept-Encoding`, and makes a compressed answer's `ETag` weak. Provide it outside `OutputCache` and `ConditionalRequests`, so cached answers are compressed on the way out. Brotli isn't offered, because Blood has no Brotli encoder. Compressing secrets next to text an attacker controls, over TLS, leaks them through sizes (BREACH), which is why .NET turns compression off for HTTPS by default. List such endpoints in `exclude_paths`.

`plasma.compress.RequestDecompression(plasma.compress.DecompressionOptions {})` decodes `gzip`, `deflate` and `zstd` request bodies before the handler, up to `max_bytes` (10 MiB) decoded, so a small zip bomb gets `413`.

## Databases

The [`orm`](https://github.com/dbettin/blood-orm) package gives an app typed models, queries and relations, migrations generated from the models, and checked SQL, on Blood's `sql.Db`. `plasma.orm`, which ships in blood-orm next to the ORM, fits it into the app the way EF Core fits into ASP.NET Core:

| .NET 11 | Blood |
|---|---|
| `AddDbContext<T>(o => o.UseNpgsql(...))` | `provide { pg.sql.Pooled(pool) }` around the server, from `pg.sql.Pool.open_url(url)?` |
| a `DbContext` or repository injected into handlers | a service such as `TodoRepo`, and a layer `TodoRepo.Sql: TodoRepo needs { sql.Db }` |
| `context.Database.Migrate()` at startup | `plasma.orm.start(migrations(), .Migrate)` before serving; `.Verify` refuses to start with pending migrations |
| `dotnet ef migrations add AddDue` | `orm.new_migration(files, "add_due", models())`, from the app's `migrate new` command |
| `AddDbContextCheck<T>()` | `plasma.orm.DatabaseHealth(migrations())`, or `plasma.orm.database_check(...)` in your own `HealthChecks` layer |
| `DbUpdateException` handling | `plasma.orm.answer(try repo_call())?` in a handler that `fails { plasma.orm.DatabaseError }` |

`start` also refuses a database whose applied migrations were edited, or that has migrations the build doesn't know, which happens when an older build is deployed against a newer database. Readiness is `Unhealthy` while the database doesn't answer and `Degraded` while migrations are pending. A handler's database failure answers `404` for `NotFound`, `409` for a constraint, `503` when the database is down, busy or slow, and `500` otherwise, with no detail. `sql.Db` isn't `shareable`, so with `serve_parallel` each thread opens its own pool. blood-orm's [`examples/todo_db`](https://github.com/dbettin/blood-orm/tree/main/examples/todo_db) is a complete API on PostgreSQL.

## Caching

`plasma.cache` covers ASP.NET Core's caching: a HybridCache for handlers, output caching for whole responses, cache headers for clients and proxies, and conditional requests. It builds on Blood's `cache` package for the in-memory tier, `std.sync.SingleFlight` for stampede protection, `pool` and `redis` for the Redis tier, and `std.hash.blake3` for `ETag`s.

### HybridCache

`plasma.cache.HybridCache.Memory(options)` keeps values in this process's memory, shared by every server thread, in front of a `plasma.cache.DistributedCache`. Like the rate-limit store, it is shareable: provide it once around `plasma.host.serve_parallel`.

```rust
provide {
    std.tasks.PoolTasks, TodoStore.Memory,
    plasma.cache.DistributedCache.None, plasma.cache.HybridCache.Memory(plasma.cache.HybridCacheOptions {}),
} {
    plasma.host.serve_parallel(port, std.tasks.Tasks.width()) { listener => try serve_shard(listener, ...) }?
}
```

Handlers read through it with typed functions that store JSON. Put it in front of something slow, such as a database or another service. A hit still costs a lookup and a JSON decode, so over an in-memory store like the to-do sample's it only adds work, and the sample's `get` reads its store directly:

```rust
fn get(id: u64) -> Product fails { plasma.results.NotFound } {
    let found: Result<Product, plasma.results.NotFound> = plasma.cache.try_get_or_create<Product, plasma.results.NotFound>("product:$id", plasma.cache.EntryOptions { expiration_ms: 60_000 }) {
        match ProductDb.find(id) {
            .Some(p) => .Ok(p),
            .None => .Err(plasma.results.NotFound {}),
        }
    }
    found?
}
```

- **Stampede protection.** Concurrent callers asking for the same missing key, on any thread, wait for one factory run and share its value, as .NET's HybridCache does. A test runs 8 callers on the thread pool against a 100 ms factory and counts one run.
- **Failures aren't cached.** `try_get_or_create` returns the factory's failure to its caller and stores nothing. Callers that were waiting on it then run the factory themselves. `get_or_create` takes a factory that can't fail.
- **Expiration.** `EntryOptions.expiration_ms` is how long an entry lives (.NET's `Expiration`), and `local_expiration_ms` how long this process keeps its copy (`LocalCacheExpiration`). `local: false` or `distributed: false` skips a tier.
- **Tags.** `EntryOptions.tags` labels entries, and `HybridCache.remove_by_tag(tag)` removes every entry with that tag, or every entry for `"*"`. Like .NET, removal is logical: an entry stored before its tag's removal counts as missing from then on. In this process that takes effect at once. On other servers it takes effect when they next read the entry from the distributed tier, so a copy they already hold locally lasts until its `local_expiration_ms`. Keep that short for data other servers change.
- **Limits.** The local tier holds `max_local_bytes` (64 MiB by default) and forgets the least recently used entries first. Values over `max_value_bytes` (1 MiB) and keys over `max_key_length` (1,024) are never stored, as in .NET. When nothing can be stored, because the key is too long, `max_value_bytes` is `0` or the entry turns off both tiers, the typed functions call the factory directly: no lookup, no JSON and no waiting on other callers.
- **Not HashDoS-resistant.** Blood's `cache` package hashes keys without a seed. Build keys from values you control, such as ids, rather than raw client input.

`plasma.cache.HybridCache.stats()` reports local hits, distributed hits, misses and factory runs.

### The distributed tier

`plasma.cache.DistributedCache` is .NET's `IDistributedCache`: bytes by key with a time to live.

- `DistributedCache.None`, the default, stores nothing, so the HybridCache is local only.
- `DistributedCache.Memory(max_bytes)` keeps the store in this process, for tests and single-process deployments.
- `DistributedCache.Redis(plasma.cache.RedisOptions { url: "redis://cache.internal:6379/0" })` keeps it in Redis through Blood's `redis` client, with at most `max_connections` connections (16) shared by every thread. Values are written with `SET ... PX`, so Redis expires them, and tag removals are recorded in Redis so other servers see them.

A distributed tier that fails answers as if the key were missing: when Redis is down, slow past `timeout_ms` (500 ms) or out of free connections, requests carry on from the local tier and the factories, and the tier is skipped for `retry_ms` (1 s) before a reconnect. Comparing tag removals across servers uses wall-clock time, so their clocks must agree. Blood's TLS is unaudited, so reach Redis over a private network rather than `rediss://`.

### Output caching

`plasma.cache.OutputCache(contract, options)` answers `GET` requests from the HybridCache without running the handler, and keeps the handler's `200` answers there. Policies and rules work like the rate-limit ones, by operation or route group, and a name the API doesn't have stops the server from starting:

```rust
plasma.cache.OutputCacheOptions {
    policies: [
        plasma.cache.OutputCachePolicy { name: "mine", duration_ms: 60_000, caller_tags: ["todos"] },
        plasma.cache.OutputCachePolicy { name: "catalog", duration_ms: 300_000, vary_by_query: ["page"], tags: ["products"], shared: true },
    ],
    rules: [plasma.cache.cache_output("list", "mine"), plasma.cache.cache_output_group("/api/products", "catalog")],
}
```

- **Private by default.** Each signed-in caller gets their own entries, keyed by the `Principal.id()` that `Authorize` puts in `plasma.authz.Caller`. A request that carries `Authorization`, `Cookie` or `X-API-Key` without an attached caller isn't cached at all. `shared: true` lets every caller share one entry, for answers that don't depend on who asks. So provide `OutputCache` before `plasma.authz.Authorize` in the `provide` list: it then sees only authorized requests, with their caller.
- **Eviction.** `tags` label every entry of a policy, and `caller_tags: ["todos"]` labels a caller's entries `todos:` followed by their id, so a handler drops just that caller's lists after a write with `HybridCache.remove_by_tag("todos:${me.id()}")`. `HybridCache.remove_by_tag(plasma.cache.OUTPUT_TAG)` empties the output cache.
- **What's kept.** `200` answers that don't set a cookie, don't say `Cache-Control: no-store` and fit in `max_body_bytes` (1 MiB). Kept answers get a strong `ETag` if they have none, and answers from the cache carry `Age`. Query parameters not in `vary_by_query` are ignored, and parameter order doesn't matter. `HEAD` passes through.
- **Locking.** Concurrent requests for the same missing entry wait for one handler run, as .NET's output cache does by default.
- `base: "policy"` applies a policy to every `GET` endpoint no rule names (.NET's `AddBasePolicy`), and `plasma.cache.no_output_cache("operation")` exempts one.

### Cache headers and conditional requests

- `plasma.cache.ResponseCache(contract, rules)` adds an endpoint's `Cache-Control` and `Vary` to its successful `GET` answers unless the handler set its own, like .NET's `[ResponseCache]` attribute. Provide it before `plasma.harden.SecurityHeaders`, whose `Cache-Control: no-store` default then covers only endpoints without a rule.
- `plasma.cache.ConditionalRequests(plasma.cache.ConditionalOptions {})` gives `200` answers a strong `ETag` hashed from the body when they have none, and answers `304 Not Modified` without a body when `If-None-Match` lists it (weak comparison, `*` included), or, without `If-None-Match`, when `If-Modified-Since` is no earlier than the answer's `Last-Modified`. The handler still runs, so put `OutputCache` inside it to skip that too.

The to-do example uses all four. Lists are output-cached per caller and dropped on each write, single to-dos go through the HybridCache, and `/api/todos` answers carry `Cache-Control: private, no-cache` with an `ETag`, so browsers revalidate and get `304`s:

```rust
provide {
    plasma.authz.Caller.Slot, TodosApp, http.Exchange.FromApp,
    plasma.cache.OutputCache(contract, output_cache()),
    plasma.authz.Authorize(contract, rules),
    plasma.cache.ResponseCache(contract, response_caching()),
    plasma.cache.ConditionalRequests(plasma.cache.ConditionalOptions {}),
    ...
    plasma.harden.SecurityHeaders(headers),
} { ... }
```

### What caching saves

[`bench/cache.sh`](../bench/cache.sh) builds the to-do example twice, as it ships and with caching off (no output cache, and a HybridCache that stores nothing), both with the rate limits raised. It fills each store to its cap of 100,000 to-dos, 1,000 for each of 100 callers, then loads one caller's requests with 64 connections. The example's store scans every to-do to list or find one, so it stands in for a slow database query. On a 4-vCPU orb (Xeon at 2.6 GHz), with the server on 2 vCPUs and `oha` on the other 2, two runs gave:

| Request | Caching off, req/s | Caching on, req/s | p99 ms, off → on |
|---|---:|---:|---:|
| `GET /api/todos`, the caller's 1,000 to-dos | 2,624 to 2,854 | 37,019 to 37,394 | 34 to 39 → 3.2 to 3.3 |
| The same with a current `If-None-Match` (`304`) | 2,813 to 2,870 | 66,416 to 71,867 | 37 to 39 → 1.7 to 2.0 |
| `GET /api/todos/99500` | 6,869 to 7,389 | 104,760 to 107,802 | 14 to 15 → 1.2 to 1.3 |

Every answer was the expected `200` or `304`. With caching off, a `304` saves only the body, because the handler still runs. These numbers show what a cache hit skips. A handler that is already cheap gains little, and the benchmark doesn't measure how much the cache costs it.

## Settings

`plasma.config` reads typed settings the way Effect's `Config` and `ConfigProvider` do, and covers what .NET's configuration and options binding do. A settings struct says what the app needs: its fields, their types and their defaults. It derives `std.Json` and `std.JsonSchema`, and `plasma.validation.Validate` for rules:

```rust
@derive(std.Json, std.JsonSchema, plasma.validation.Validate)
pub struct Settings {
    pub port: u16 = 8080,
    @plasma.validation.Validate(min_length: 32)
    pub jwt_secret: plasma.config.Secret,
    @plasma.validation.Validate(min_length: 32)
    pub key: Option<plasma.config.Secret> = .None,
    pub api: plasma.stack.ApiSettings = plasma.stack.ApiSettings {},
}

provide {
    plasma.config.ConfigProvider.From([
        .Values { snapshot: config.load_toml_file("todo_api.toml", true)? },
        .Env { prefix: "TODO_API_" },
        .Args { args: std.os.args() },
    ]),
} {
    let settings: Settings = plasma.config.load_valid<Settings>("")?
}
```

A `plasma.config.ConfigProvider` only reads raw text at a path, such as `["api", "hosts"]`. Its layers are the sources, and swapping the layer swaps every source, as a test does:

| Effect / .NET | `plasma.config` |
|---|---|
| `ConfigProvider.fromEnv`, .NET's `Section__Key` variables | `Source.Env { prefix: "APP_" }`: the path `["api", "hosts"]` reads `APP_API__HOSTS` |
| `ConfigProvider.fromUnknown`, `appsettings.json` | `Source.Values` with a snapshot from Blood's `config` package: a TOML or `.env` file, or pairs in a test |
| .NET's command-line provider | `Source.Args`: `--api.hosts=a` or `--api:hosts a` |
| `ConfigProvider.layer(provider)` | `ConfigProvider.From(sources)`, where later sources win, or `ConfigProvider.Values(snapshot)` in a test |
| `ConfigProvider.layerAdd(p, { asPrimary: true })`, `layerAdd(p)` | `ConfigProvider.Add(source)` in front of the provider before it, `ConfigProvider.Fallback(source)` behind it |
| `Config.nested("database")`, `GetSection("Database")` | `plasma.config.load<T>("database")` |
| `Config.redacted`, `Redacted<string>` | `plasma.config.Secret`, which shows as `<REDACTED>` |
| `Config.withDefault`, `Config.option` | the field's default, and `Option<T>` |
| `ValidateOnStart()` | `load_valid<T>`, which runs the type's `plasma.validation` rules |

`load<T>` walks `T`'s JSON Schema and looks up each field at its path. A field no source has keeps its default, so a section can set one field and keep the rest. A list is one comma-separated value (`APP_HOSTS=a,b`) or indexed paths (`APP_HOSTS__0`), and a list of objects is read by index. Values are checked against the schema: integer bounds, `true`/`false`/`yes`/`no`/`1`/`0`, and an enum's variant names.

Every problem is reported at once, with the path and where the value came from, and never the value:

```text
todo_api: configuration error (2 issues):
  1. port: invalid value: expected a whole number from 0 to 65535 (from env TODO_API_PORT)
  2. jwt_secret: missing: set key jwt_secret or env TODO_API_JWT_SECRET or flag --jwt_secret
```

A broken validation rule reads the same way, with the rule's message from `plasma.validation.Messages`. Validation runs after the values decode, so it reports once the values themselves are right. A `Secret` prints `<REDACTED>` through `std.Show`, string interpolation and so logs, and encodes to JSON as `<REDACTED>` too, as Effect's `Redacted` does, so settings encoded into a response or a log don't carry it. Call `secret.expose()` to read it. Rules such as `min_length` still check it: `@derive(plasma.validation.Validate)` reads a `Secret` field's text through the `plasma.validation.Text` trait instead of its JSON form.

`plasma.stack.ApiSettings` is what a deployment changes in `ApiOptions` without code: `hosts`, `https_redirect`, `timeout_ms`, `cors_origins`, `rate_limits` by policy name, `log_headers`, `compress_min_bytes` and `tick_ms`. Every field is optional, and `settings.apply(api_options, "api")?` changes only what is set, so the app's code still decides the rest. A rate limit naming a policy the app doesn't have stops startup. The settings are read once at startup; changing a file takes a restart.

## API versions

`plasma.versioning` follows Effect's `HttpApi`, which has no versioning module of its own: each version is an API value with its own groups and document, composed from shared parts. Here a version is a set of operations of the served contract. `Version.of` takes all of a contract's operations, and `with` and `without` compose from there, as `addHttpApi` merges groups. A route that changes in a new version is an operation of its own, usually under the version's path, and every other operation belongs to both versions:

```rust
// In the service: version 2 answers the list as a page.
@http.get(path: "/v2/todos")
fn list_v2() -> TodoPage fails { http.Answered }

pub fn versions() -> plasma.versioning.VersioningOptions {
    let all: http.ApiContract = Todos.Http.contract()
    plasma.versioning.VersioningOptions {
        versions: [
            plasma.versioning.Version.of("1", all).without(["list_v2"]),
            plasma.versioning.Version.of("2", all).without(["list"]),
        ],
        default: "1",
    }
}
```

`plasma.versioning.ApiVersioning(contract, versions())` then does what Asp.Versioning does for minimal APIs. Provide it outside the app's own layers, such as the output cache, and inside `Authorize`, with `plasma.versioning.Requested.Slot` before the handlers. It works like this:

- **Reading.** It reads the version a request names from a URL segment (`/api/v2/...`, from the template `/api/v{version}`), an `api-version` header, an `?api-version=` query, or, when `VersioningOptions.readers` lists `.MediaType {}`, a media type parameter in `Accept` or `Content-Type` (`application/json; v=2`). The media type reader is opt-in, since a client may already send such a parameter for other reasons; the to-do example turns it on. A request that names none gets `default`.
- **Refusing.** A version the route's operation isn't in gets a `400` RFC 9457 problem with `code: "UnsupportedApiVersion"` and the versions the route has. When two readers disagree, the answer is `400` with `AmbiguousApiVersion`.
- **Reporting.** Every answer from a versioned route lists the versions it is in as `api-supported-versions` and `api-deprecated-versions`.
- **Deprecation.** A deprecated version's answers also carry `Deprecation` (RFC 9745, `@<seconds>`), `Sunset` (RFC 8594) and `Link` with `rel="deprecation sunset"`, from the version's `deprecated_at`, `sunset` and `link`.
- **Handlers.** A handler that serves several versions differently reads `plasma.versioning.Requested.get()`.
- **Startup.** It refuses to start with a version that names an operation the contract doesn't have, two versions with one name, or a default that isn't a version. Call `plasma.versioning.check` first to fail before any thread starts.

Authorization runs first, so a request without a token gets `401` whatever version it names. Routes outside the contract, such as health probes and the documents, aren't versioned.

`plasma.versioning.document(contract, version, schemas, options)` builds one version's OpenAPI document, as Effect gives each `HttpApi` its own. It lists only that version's operations and keeps only the authorization rules for them, so a rule for a v2-only operation doesn't fail the v1 document. Its `info.version` is the version's name, and a deprecated version says so in the description. `options.version` still picks OpenAPI 3.2 or 3.1. Serve the extra documents with `ApiOptions.documents`:

```rust
let api: plasma.stack.ApiOptions = api_options(openapi("1", .V3_2)?)
api.documents = [("/openapi/v2.json", openapi("2", .V3_2)?)]
```

## Putting it together

`plasma.stack.serve_api_on(listener, api)` serves an API inside every default layer, in a fixed order. `ApiOptions` names the contract and the authorization rules, and every other field has a secure default: hosts limited to loopback, security headers, 30-second timeouts, compression, `ETag`s, health probes, and the request log. The app provides what is its own (its handlers, the layers that belong inside authorization such as `OutputCache`, and its `http.SseHub` and `http.Ticker`), then calls it:

```rust
let api: plasma.stack.ApiOptions = plasma.stack.ApiOptions {
    contract: Todos.Http.contract(),
    authorization: authorization(),
    cors: cors_policies(),
    rate_limits: rate_limits(),
    openapi: document,
}
provide {
    std.Log.Null, log.Stderr(log.Stderr.Config {}), plasma.observe.TaggedLog,
    plasma.authz.Caller.Slot, TodoChecks, TodosApp, http.Exchange.FromApp,
    plasma.cache.OutputCache(api.contract, output_cache()),
    http.SseHub.None, http.Ticker.None,
} {
    plasma.stack.serve_api_on(listener, api)?
}
```

From the app outward, the layers are:

1. `RequestDecompression`
2. `Authorize`
3. `ResponseCache`
4. `ConditionalRequests`
5. `openapi.Serve`
6. `ResponseCompression`
7. `RequestTimeouts`
8. `RateLimit`
9. `CorsPolicies`
10. `HttpsRedirection`
11. `Health`
12. `AllowedHosts`
13. `SecurityHeaders`
14. `RequestMetrics`
15. `RequestLog`

`Serve` sits outside `Authorize`, so the document is public, as .NET's is. `AllowedHosts` sees each request before the redirect, so only allowed hosts are redirected to. `RateLimit` sits inside `CorsPolicies`, so browsers can read a `429` and, since the policy exposes it, its `Retry-After`. `ResponseCompression` sits outside `Serve` and the caches, so the document and cached answers go out compressed. `Health` sits outside the redirect, the rate limits and `Authorize`, so a probe needs no token, isn't counted and isn't redirected, but inside `AllowedHosts`. `RequestMetrics` and `RequestLog` come last, so refusals and probes are measured and logged too.

`plasma.observe.ServeMetrics` isn't in the list, because it answers anyone. The to-do example serves its metrics from the admin-only `GET /api/admin/metrics` with `plasma.observe.metrics_response()`.

A configuration a layer refuses, such as a rule naming an unknown operation, a host pattern that can't match or HTTPS port 0, fails `serve_api_on` with a `std.sys.IoError` whose message starts with `configuration:`. Layers check their options before the server accepts a connection, so under `serve_parallel` every thread stops at once and the error is reported once.

To change the order or leave a default out, list the layers yourself and end in `plasma.host.serve_on(listener)`, as `serve_api_on` does. In tests, list the layers you exercise and call `http.TestServer.new()?.call(...)`; [`examples/todo_api/api_tests.blood`](../examples/todo_api/api_tests.blood) shows each case, and [`parallel_tests.blood`](../examples/todo_api/parallel_tests.blood) serves the whole stack on real sockets. The to-do example's readiness check, `TodoChecks`, reports `Degraded` once its store is full.

## OpenAPI

Blood's `http.ApiContract.openapi()` lists paths, methods and success statuses. `plasma.openapi` fills in the rest, from what the app already declares:

```rust
@derive(http.Api, plasma.openapi.Schemas)
@http.Api(prefix: "/api", description: "To-dos")
pub service Todos { ... }

let document = plasma.openapi.document(Todos.Http.contract(), [Todos.schemas()], plasma.openapi.Options {
    info: plasma.openapi.Info { title: "To-dos", version: "1.0.0" },
    security: [("Bearer", plasma.openapi.SecurityScheme.Bearer {}), ("ApiKey", plasma.openapi.SecurityScheme.ApiKey {})],
    authorization: .Some(authorization()),
})?
```

- `@derive(plasma.openapi.Schemas)` works out at compile time the JSON Schema of every type an operation takes or returns, as `std.Json` encodes it: unit enum variants as strings, other variants as `{"Variant": {...}}`, `Option` as nullable, and a field with a default as not required. It also keeps each operation's doc comment.
- Parameters get their location and schema, and a body gets a `requestBody`. An operation that takes a body also lists `400` with `HttpValidationProblemDetails`.
- A typed result becomes the success response: JSON for a type, `text/plain` for `str`, no content for `()`. Each `plasma.results` error in the `fails` row adds its status as an RFC 9457 problem; `Options.errors` gives statuses for your own error types.
- The authorization rules decide each operation's `security`: `[]` for public routes, every scheme for protected ones, with the scopes their policies require, plus `401`, and `403` when a policy checks scopes, roles or claims. A rule that names a missing operation or policy fails with `DocumentError`, as `Authorize` refuses to start.

- `Options.types` replaces a derived schema with a richer one, such as `NewTodo.json_schema()` from `@derive(plasma.validation.Validate)`, so the document shows the validation rules.

The document is OpenAPI 3.2, as .NET 11's is, and passes Redocly's validation of it. Set `Options.version` to `.V3_1` for consumers that don't read 3.2 yet. As of late 2026 those include OpenAPI Generator, the JavaScript Swagger Parser (and swagger-cli and orval on top of it), openapi-typescript, oapi-codegen, Prism, Spectral, FastMCP, Azure API Management and springdoc. Swagger UI from 5.32, Scalar, Kiota and Redocly read 3.2. A 3.1 document is the same apart from its version string and stream routes, and Redocly validates it too. Rules written by hand in `impl Validate` are code, so they don't reach it. And a deriver only sees doc comments and attributes on the type it's attached to, so a type that only `@derive(plasma.openapi.Schemas)` describes has no descriptions, and a field renamed with `@std.Json(rename: ...)` keeps its Blood name.

## Event streams

An operation streams Server-Sent Events by declaring `kind: .Sse` and returning a `plasma.sse.Stream<T>`, where `T` is the event type. The handler picks the stream, such as one per caller, and anything that changes publishes to it. Both go through one function, so the topic and the event type can't drift apart, and publishing a value of another type doesn't compile:

```rust
@derive(std.Json, Eq, Show)
pub enum TodoEvent {
    Created { todo: Todo },
    Removed { id: u64 },
}

pub fn todo_events(owner: str) -> plasma.sse.Stream<TodoEvent> { plasma.sse.Stream { topic: "todos:$owner" } }

// In the service:
@http.get(path: "/todos/events", kind: .Sse)
fn events() -> plasma.sse.Stream<TodoEvent> fails { http.Answered }

// In the handlers:
fn events() -> plasma.sse.Stream<TodoEvent> fails { http.Answered } { todo_events(plasma.auth.CurrentUser.get()?.id()) }
let _ = todo_events(me.id()).publish(TodoEvent.Created { todo: todo.clone() }, "created")
```

`plasma.sse.Streams(contract, plasma.sse.StreamOptions {})` turns a stream operation's `200` into `text/event-stream`. Provide it outside the app's handlers and inside `Authorize`, so a stream is authorized like any other route, and a refusal such as a `401` goes out as a plain answer. Events are `std.Json` text, one `data` line each, named by `publish`'s second argument. Each stream starts with `retry: 3000` (`retry_ms`), and gets a `: keep-alive` comment after 15 idle seconds (`heartbeat_ms`).

Events go through a `plasma.sse.EventLog`, provided once around `plasma.host.serve_parallel` with `plasma.sse.EventLog.Memory(plasma.sse.EventLogOptions {})`. Every thread reads the same log, so an event published while handling a request on one thread reaches streams open on all of them. The log numbers each stream's events from 1 and sends the number as the event's `id`. A client that reconnects with `Last-Event-ID` gets the events after it, from the last 256 it keeps per stream (`keep`). A stream sends what's new, then waits for the server's next turn, so serve with `http.ServeOptions.tick_ms` set to how soon events must arrive. The to-do example uses `.Some(50)`.

`plasma.openapi` describes a stream's events with OpenAPI 3.2's `itemSchema`: each item has `data`, JSON with the event type's schema as its `contentSchema`, and `event`, `id` and `retry`. 3.1 has no `itemSchema`, so a 3.1 document lists a stream route as `text/event-stream` with a string `schema`, and puts the same item schema under `x-itemSchema`. Blood's `@derive(http.Api)` records only the route's kind, so `@derive(plasma.openapi.Schemas)` reads the event type from the `plasma.sse.Stream<T>` the operation returns.

Streams don't use `http.SseHub`. Its frames have no `retry` field, and each hub belongs to one thread, so the stream writes its own frames as a pulled body instead. The MCP endpoint keeps its own SSE handling: its listen streams carry JSON-RPC messages for one connection rather than typed events for an audience, and it already fans out across threads with `mcp.http.Relay`. A stream of `mcp` notifications could use `plasma.sse` later, which would also give it `Last-Event-ID` resumption.

## Web pages

[blood-web](https://github.com/anomalyco/blood-web) renders a `web.View` to HTML and runs WASM islands in the browser, but has no server. `plasma.web` serves its pages from an ordinary `@derive(http.Api)` service, so a page shares routing, authentication, authorization and middleware with the API next to it, the way Razor Pages sit next to minimal APIs in ASP.NET Core:

```rust
@derive(http.Api)
pub service Site {
    @http.get(path: "/", public: true)
    fn home() -> http.Response

    @http.post(path: "/notes", public: true)
    @http.form(input)
    @http.request(req)
    fn add(input: NewNote, req: http.Request) -> http.Response fails { plasma.results.Forbidden }

    @http.get(path: "/assets/*path", public: true)
    @http.request(req)
    fn asset(path: str, req: http.Request) -> http.Response
}

fn home() -> http.Response {
    let v = web.View.new<web.NoMsg>()
    v.h1 { v => v.text("Notes") }
    v.island_of<web.NoMsg, web_counter.State, web_counter.Msg>(web.IslandSpec { name: "counter", src: "/assets/counter.wasm" }, web_counter.init, web_counter.draw)
    plasma.web.render(web.Head.new("Notes"), v)
}
fn add(input: NewNote, req: http.Request) -> http.Response fails { plasma.results.Forbidden } {
    plasma.web.check_same_origin(req, origin)?
    ...
    plasma.web.redirect("/")
}
fn asset(path: str, req: http.Request) -> http.Response { plasma.web.Assets.respond(path, req) }
```

- `render` and `page` answer with the document and set their own `Content-Security-Policy` and `Referrer-Policy: same-origin`, which `plasma.harden.SecurityHeaders` keeps; its API defaults would block every script and make browsers post forms with `Origin: null`. Without `Head.nonce` the page is rendered in blood-web's strict CSP mode, with no inline script. A page with no client behaviour gets no `<script>` at all.
- `check_same_origin` replaces antiforgery tokens: it refuses with `403` a post whose `Sec-Fetch-Site` or `Origin` says another site sent it, using blood-web's `check_csrf`.
- `Assets.Dir(dir)` reads a folder once at startup and serves it with blood-web's MIME types and `ETag`s, answering `304` to `If-None-Match`. Names `web_build` hashed, such as `app.3f2a9c1b04de.css`, are cached for a year. `Assets.None` serves nothing.
- Form bodies bind with `@derive(http.Query)` and `@http.form`, and `@derive(plasma.validation.Validate)` checks them; show the messages on the page instead of a JSON problem.

An island is a separate package built twice: natively, so the server renders it with its own `draw`, and for `wasm32-unknown-unknown`, so the browser resumes that HTML. [`examples/web_app`](../examples/web_app) is a notes site with a counter island ([`examples/web_counter`](../examples/web_counter)); its `build-assets.sh` writes blood-dom.js, `counter.wasm` and the stylesheet to `dist/`. blood-web is pinned to a commit in `package.lock`.

## One server for an API and MCP

Blood's `http` serves one `http.Exchange`. `plasma.host` puts an `http.App` next to the exchange below it, so a derived API and `mcp.http.Endpoint` answer on one port. The app keeps route ids from 0, and the endpoint registers from `mcp.http.Options.first_route_id` up; `plasma.host.WithApp` refuses to start if the app's routes reach that range. Middleware above `WithApp` sees every request. `mcp.http.contract(options)` describes the MCP routes, so adding them to the API's contract lets `Authorize` and OpenAPI cover them:

```rust
provide {
    TodoStore.Memory, plasma.validation.Messages.English, plasma.auth.Authenticator.JwtBearer(move key, bearer),
    plasma.authz.Caller.Slot,
    TodoTools,  // an mcp.Handler that needs TodoStore, the same layer the API uses
    http.SseHub.Memory(http.SseHubConfig {}),
    mcp.http.Fanout.None, mcp.http.Listeners.Local, mcp.http.Hooks.None,
    mcp.http.Endpoint(mcp.http.Options { first_route_id: 1000 }),
    TodosApp,
    plasma.host.WithApp(1000),
    plasma.authz.Authorize(contract, rules), plasma.harden.Cors(origins), plasma.harden.SecurityHeaders(headers),
} {
    plasma.host.serve(8080)?
}
```

[`examples/shared_server`](../examples/shared_server) runs this: an MCP tool counts the to-dos the REST API creates, and one OpenAPI document at `/openapi/v1.json` describes both. The MCP routes are public in the merged contract, so `Authorize` lets them through. To protect the endpoint too, set `mcp.http.Options.auth` to a `plasma.auth.ProtectedResource`: the endpoint then authenticates with the same `Authenticator` layer the API uses, answers with the bearer challenges the MCP authorization spec requires, and gives tools the caller through `ctx.user()`. See [HTTP and authorization](http.md#authorization).

## Every core

`plasma.host.serve` runs on one thread. `plasma.host.serve_parallel(port, threads)` opens one `SO_REUSEPORT` listener per thread and calls your closure with each one. Services every thread must share, such as the store and the `Authenticator`, are `shareable` and are provided once around the call. The request pipeline is built per thread, in a named function that ends in `plasma.stack.serve_api_on(listener, api)` or `plasma.host.serve_on(listener)`. Blood refuses the closure when it provides non-shareable layers itself, so the stack has to live in a named function:

```rust
provide { std.tasks.PoolTasks, TodoStore.Memory, plasma.validation.Messages.English, plasma.auth.Authenticator.JwtBearer(move key, bearer) } {
    plasma.host.serve_parallel(port, std.tasks.Tasks.width()) { listener => try serve_shard(listener, api) }?
}

fn serve_shard(listener: std.os.Fd, api: plasma.stack.ApiOptions) needs { TodoStore, plasma.validation.Messages, plasma.auth.Authenticator, ... } fails { std.sys.IoError } {
    provide { std.Log.Null, plasma.observe.TaggedLog, plasma.authz.Caller.Slot, TodoChecks, TodosApp, http.Exchange.FromApp, http.SseHub.None, http.Ticker.None } {
        plasma.stack.serve_api_on(listener, api)?
    }
}
```

Both examples serve this way, with one thread per CPU the process may use, so `taskset` sets their size. A layer whose state lives in the layer itself, rather than in a shareable service, gets one copy per thread. That is what `plasma.authz.Caller.Slot` and `plasma.observe.TaggedLog` need: they hold the caller and the request their thread is handling, so each thread provides its own. With the MCP endpoint on the same server, provide `mcp.http.Fanout.Memory` around the call. Each thread then provides `mcp.http.Relay` as its `http.Ticker` and serves with `tick_ms: .Some(mcp.http.RELAY_MS)`, so change notifications reach listen streams on every thread, as `examples/shared_server` does. On a 4-core orb, with `oha` on the same cores, the to-do API answers about 138k authenticated `GET`s a second on every core and 43k pinned to one.

## Benchmarks

TechEmpower's Framework Benchmarks were archived in March 2026. The suites in use now are [HttpArena](https://http-arena.com), [the-benchmarker/web-frameworks](https://github.com/the-benchmarker/web-frameworks) and [Sharkbench](https://sharkbench.dev). [`examples/bench_server`](../examples/bench_server) implements two of them with `@derive(http.Api)`, and its tests apply each suite's correctness rules:

- HttpArena's HTTP/1.1 `baseline` (`/baseline11`, including chunked bodies) and `json` (`/json?k=`, any document, every array reordered) profiles.
- the-benchmarker's v2 contract: `/`, `/user/{id}`, `POST /user`, `/serialization` and `/deserialization`. Its `/upload` route needs multipart parsing, which Blood's `http` doesn't have yet.

Sharkbench needs its own data-source service and isn't included. `bench-server PORT` listens on loopback with one thread per CPU it may use, so `taskset` decides its size; `bench/run.sh` runs it next to the ASP.NET versions.

## Borrowed from Effect

Blood's services are the same idea as Effect's layers, so three Effect patterns carry over directly: the caller as a provided service (`CurrentUser`), predefined error types for common statuses (`NotFound`, `Forbidden` and the rest), and swapping layers in tests instead of mocking. Errors and security shown in the OpenAPI document come from the `fails` rows and the authorization rules, as Effect derives them from its groups. Effect's one schema for decoding, validation and OpenAPI is `@derive(plasma.validation.Validate)`: one set of field rules checks requests and describes them. `plasma.cache.get_or_create` behaves like Effect's `Cache.get`: concurrent lookups of a missing key share one run of the lookup. Unlike Effect's `Cache`, a failed lookup isn't kept.

## Not yet ported

In caching, Effect's request batching (`RequestResolver`) and range requests aren't ported.
