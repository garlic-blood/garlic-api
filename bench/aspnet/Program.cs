// examples/todo_api on ASP.NET Core minimal APIs: the same routes, HS256 JWT bearer tokens with
// the same issuer, audience and claims, the same policies (deny by default, `todos:write` scope to
// write, `admin` role under /api/admin), the same validation rules, OpenAPI at /openapi/v1.json,
// CORS and the same security headers.
//
//     TODO_API_JWT_SECRET=... bin/TodoApi 8080
using System.ComponentModel.DataAnnotations;
using System.Security.Claims;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Http.HttpResults;
using Microsoft.IdentityModel.Tokens;

var secret = Environment.GetEnvironmentVariable("TODO_API_JWT_SECRET")
    ?? throw new InvalidOperationException("set TODO_API_JWT_SECRET");
var port = args.Length > 0 ? int.Parse(args[0]) : 8080;

var builder = WebApplication.CreateSlimBuilder(args);
builder.Logging.ClearProviders();
builder.WebHost.UseUrls($"http://127.0.0.1:{port}");

builder.Services.ConfigureHttpJsonOptions(o => o.SerializerOptions.TypeInfoResolverChain.Insert(0, AppJson.Default));
builder.Services.AddProblemDetails();
builder.Services.AddValidation();
builder.Services.AddOpenApi(o => o.AddDocumentTransformer((doc, _, _) =>
{
    doc.Info.Title = "To-dos";
    doc.Info.Version = "1.0.0";
    return Task.CompletedTask;
}));

builder.Services.AddAuthentication().AddJwtBearer(o =>
{
    o.MapInboundClaims = false;
    o.TokenValidationParameters = new TokenValidationParameters
    {
        ValidIssuer = "https://login.example.com",
        ValidAudience = "todo-api",
        IssuerSigningKey = new SymmetricSecurityKey(Encoding.UTF8.GetBytes(secret)),
        ValidAlgorithms = [SecurityAlgorithms.HmacSha256],
        RequireExpirationTime = true,
        ClockSkew = TimeSpan.FromSeconds(60),
        NameClaimType = "sub",
        RoleClaimType = "roles",
    };
});
builder.Services.AddAuthorizationBuilder()
    .SetFallbackPolicy(new AuthorizationPolicyBuilder().RequireAuthenticatedUser().Build())
    .AddPolicy("todos.write", p => p.RequireAuthenticatedUser().RequireAssertion(c => HasScope(c.User, "todos:write")))
    .AddPolicy("admin", p => p.RequireRole("admin"));

builder.Services.AddCors(o => o.AddDefaultPolicy(p => p
    .WithOrigins("http://localhost:5173")
    .WithHeaders("Authorization", "Content-Type")
    .SetPreflightMaxAge(TimeSpan.FromSeconds(600))));

builder.Services.AddSingleton<TodoStore>();

var app = builder.Build();

app.Use((context, next) =>
{
    var h = context.Response.Headers;
    h.XContentTypeOptions = "nosniff";
    h.XFrameOptions = "DENY";
    h.ContentSecurityPolicy = "default-src 'none'; frame-ancestors 'none'";
    h["Referrer-Policy"] = "no-referrer";
    h.CacheControl = "no-store";
    h["Cross-Origin-Resource-Policy"] = "same-origin";
    return next(context);
});
app.UseCors();
app.UseAuthentication();
app.UseAuthorization();

app.MapOpenApi().AllowAnonymous();

var api = app.MapGroup("/api");
api.MapGet("/health", () => "ok").AllowAnonymous();

var todos = api.MapGroup("/todos");
todos.MapGet("/", (TodoStore store, ClaimsPrincipal user) => store.List(Owner(user)));
todos.MapGet("/{id}", Results<Ok<Todo>, NotFound> (ulong id, TodoStore store, ClaimsPrincipal user) =>
    store.Find(id) is { } t && t.Owner == Owner(user) ? TypedResults.Ok(t) : TypedResults.NotFound());
todos.MapPost("/", (NewTodo input, TodoStore store, ClaimsPrincipal user) =>
{
    var todo = store.Add(Owner(user), input.Title!.Trim(), input.Tags);
    return TypedResults.Created($"/api/todos/{todo.Id}", todo);
}).RequireAuthorization("todos.write");
todos.MapDelete("/{id}", Results<NoContent, NotFound> (ulong id, TodoStore store, ClaimsPrincipal user) =>
{
    if (store.Find(id) is not { } t || t.Owner != Owner(user)) return TypedResults.NotFound();
    store.Remove(id);
    return TypedResults.NoContent();
}).RequireAuthorization("todos.write");

api.MapGroup("/admin").RequireAuthorization("admin")
    .MapGet("/stats", (TodoStore store) => new Stats(store.Count()));

Console.Error.WriteLine($"todo_api (ASP.NET): serving http://127.0.0.1:{port}/api");
app.Run();

static string Owner(ClaimsPrincipal user) => user.FindFirstValue("sub") ?? "";

static bool HasScope(ClaimsPrincipal user, string scope)
{
    foreach (var c in user.FindAll("scope"))
        foreach (var s in c.Value.Split(' ', StringSplitOptions.RemoveEmptyEntries))
            if (s == scope) return true;
    return false;
}

public sealed record Todo(ulong Id, string Title, List<string> Tags, string Owner);

public sealed record Stats(ulong Todos);

/// The body of POST /api/todos, with examples/todo_api's rules.
public sealed class NewTodo
{
    [Required, MaxLength(100)]
    public string? Title { get; set; }

    [MaxLength(5), ItemsRequired(MaxLength = 20)]
    public List<string> Tags { get; set; } = [];

    [HttpUrl]
    public string? Link { get; set; }
}

/// plasma's `url: true`: empty, or an absolute http or https URL. .NET's [Url] also accepts ftp.
[AttributeUsage(AttributeTargets.Property)]
public sealed class HttpUrlAttribute : ValidationAttribute
{
    public override bool IsValid(object? value) =>
        value is not string s || s.Length == 0
        || (Uri.TryCreate(s, UriKind.Absolute, out var u) && (u.Scheme == Uri.UriSchemeHttp || u.Scheme == Uri.UriSchemeHttps) && u.Host.Length > 0);
}

/// plasma's `items_required` and `items_max_length`: every item non-blank and at most MaxLength long.
[AttributeUsage(AttributeTargets.Property)]
public sealed class ItemsRequiredAttribute : ValidationAttribute
{
    public int MaxLength { get; set; }

    public override bool IsValid(object? value) =>
        value is not IEnumerable<string> items || items.All(s => !string.IsNullOrWhiteSpace(s) && s.Length <= MaxLength);
}

/// To-dos in memory, like TodoStore.Counter in bench/plasma: a list under a lock, ids from a
/// counter, and everything forgotten once it holds Capacity.
public sealed class TodoStore
{
    private readonly Lock _lock = new();
    private readonly List<Todo> _todos = [];
    private const int Capacity = 10_000;
    private ulong _next = 1;

    public Todo Add(string owner, string title, List<string> tags)
    {
        lock (_lock)
        {
            var todo = new Todo(_next++, title, [.. tags], owner);
            if (_todos.Count >= Capacity) _todos.Clear();
            _todos.Add(todo);
            return todo;
        }
    }

    public List<Todo> List(string owner)
    {
        lock (_lock) return _todos.Where(t => t.Owner == owner).ToList();
    }

    public Todo? Find(ulong id)
    {
        lock (_lock)
        {
            foreach (var t in _todos) if (t.Id == id) return t;
            return null;
        }
    }

    public bool Remove(ulong id)
    {
        lock (_lock) return _todos.RemoveAll(t => t.Id == id) > 0;
    }

    public ulong Count()
    {
        lock (_lock) return (ulong)_todos.Count;
    }
}

[JsonSourceGenerationOptions(JsonSerializerDefaults.Web)]
[JsonSerializable(typeof(Todo))]
[JsonSerializable(typeof(List<Todo>))]
[JsonSerializable(typeof(NewTodo))]
[JsonSerializable(typeof(Stats))]
internal partial class AppJson : JsonSerializerContext;
