// The routes of examples/bench_server on ASP.NET Core minimal APIs.
//
// HttpArena (http-arena.com): /baseline11 and /json as its aspnet-minimal entry writes them
// (frameworks/aspnet-minimal/Handlers.cs and JsonArrays.cs at 3ac680c), without that entry's
// TLS, HTTP/2, database, Razor and compression setup, which these profiles don't use.
//
// the-benchmarker/web-frameworks: the v2 contract (SCENARIO.md at 44a3431). Its own ASP.NET
// entry, csharp/aspnet-minimal-api, still implements v1, so these routes follow the contract.
// /upload is left out, as in bench_server.
//
//     bin/Suites 8350
using System.Net.Http.Headers;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using Microsoft.AspNetCore.Http.HttpResults;

var port = args.Length > 0 ? int.Parse(args[0]) : 8080;

var builder = WebApplication.CreateSlimBuilder(args);
builder.Logging.ClearProviders();
builder.WebHost.UseUrls($"http://127.0.0.1:{port}");
builder.WebHost.ConfigureKestrel(o => o.AddServerHeader = false);
builder.Services.ConfigureHttpJsonOptions(o => o.SerializerOptions.TypeInfoResolverChain.Insert(0, AppJson.Default));

var app = builder.Build();

// ── HttpArena ──────────────────────────────────────────────────────────────────────────────
app.MapGet("/baseline11", Handlers.Sum);
app.MapPost("/baseline11", Handlers.SumBody);
app.MapPost("/json", Handlers.JsonPost);

// ── the-benchmarker v2 ─────────────────────────────────────────────────────────────────────
app.MapGet("/", () => { });
app.MapGet("/user/{id}", Results<JsonHttpResult<UserId>, BadRequest> (string id) =>
    id.Length == 8 && id.All(char.IsAsciiDigit) ? TypedResults.Json(new UserId(id), AppJson.Default.UserId) : TypedResults.BadRequest());
app.MapPost("/user", () => { });
app.MapGet("/serialization", Results<JsonHttpResult<List<Seeded>>, BadRequest> (HttpRequest req) =>
{
    // One `seed` and nothing else. Query collects repeated names, encoded ones included.
    if (req.Query.Count != 1 || !req.Query.TryGetValue("seed", out var values) || values.Count != 1) return TypedResults.BadRequest();
    var seed = values[0]!;
    if (seed.Length != 8 || !seed.All(char.IsAsciiLetterLower)) return TypedResults.BadRequest();
    var items = new List<Seeded>(100);
    for (var i = 0; i < 100; i++) items.Add(new Seeded(seed));
    return TypedResults.Json(items, AppJson.Default.ListSeeded);
});
app.MapPost("/deserialization", async Task<IResult> (HttpRequest req) =>
{
    if (!IsJson(req.ContentType)) return TypedResults.StatusCode(415);
    if (req.QueryString.HasValue) return TypedResults.BadRequest();
    JsonDocument doc;
    try { doc = await JsonDocument.ParseAsync(req.Body); }
    catch (JsonException) { return TypedResults.BadRequest(); }
    using (doc)
    {
        var root = doc.RootElement;
        if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("items", out var items)
            || items.ValueKind != JsonValueKind.Array || items.GetArrayLength() != 100) return TypedResults.BadRequest();
        ulong sum = 0;
        foreach (var item in items.EnumerateArray())
        {
            if (item.ValueKind != JsonValueKind.Object || !item.TryGetProperty("id", out var id)
                || id.ValueKind != JsonValueKind.Number || !id.TryGetDouble(out var d)
                || d < 0 || d > 1_000_000 || d != Math.Floor(d)) return TypedResults.BadRequest();
            sum += (ulong)d;
        }
        return TypedResults.Json(new Summary(100, sum), AppJson.Default.Summary);
    }
});

app.Run();

// application/json, any +json type, and the legacy text/x-json and application/jsonrequest.
static bool IsJson(string? contentType)
{
    if (!MediaTypeHeaderValue.TryParse(contentType, out var parsed) || parsed.MediaType is not { } type) return false;
    type = type.ToLowerInvariant();
    return type is "application/json" or "text/x-json" or "application/jsonrequest" || (type.EndsWith("+json") && type.IndexOf('/') > 0);
}

static class Handlers
{
    public static string Sum(int a, int b) => (a + b).ToString();

    public static async ValueTask<string> SumBody(int a, int b, HttpRequest req)
    {
        using var reader = new StreamReader(req.Body);
        return (a + b + int.Parse(await reader.ReadToEndAsync())).ToString();
    }

    // POST /json?k=<k>: the body parsed into JsonNode, every array reordered by k, written back.
    public static async Task<IResult> JsonPost(HttpRequest request, long k)
    {
        JsonNode? doc;
        try
        {
            doc = await JsonNode.ParseAsync(request.Body);
        }
        catch (JsonException)
        {
            return TypedResults.BadRequest();
        }
        JsonArrays.Reorder(doc, k);
        return TypedResults.Json(doc, AppJson.Default.JsonNode);
    }
}

// HttpArena's JsonArrays: every array, at every depth, reversed and then rotated right by k.
static class JsonArrays
{
    public static void Reorder(JsonNode? node, long k)
    {
        switch (node)
        {
            case JsonArray array:
                var items = new JsonNode?[array.Count];
                for (var i = 0; i < items.Length; i++)
                {
                    items[i] = array[i];
                }
                array.Clear();
                foreach (var item in items)
                {
                    Reorder(item, k);
                }
                var n = items.Length;
                var r = n > 0 ? (int)(k % n) : 0;
                for (var j = 0; j < n; j++)
                {
                    var fromReversed = j < r ? n - r + j : j - r;
                    array.Add(items[n - 1 - fromReversed]);
                }
                break;
            case JsonObject obj:
                foreach (var (_, value) in obj)
                {
                    Reorder(value, k);
                }
                break;
        }
    }
}

public sealed record UserId(string Id);
public sealed record Seeded(string Seed);
public sealed record Summary(ulong Count, ulong Checksum);

[JsonSourceGenerationOptions(JsonSerializerDefaults.Web)]
[JsonSerializable(typeof(UserId))]
[JsonSerializable(typeof(List<Seeded>))]
[JsonSerializable(typeof(Summary))]
[JsonSerializable(typeof(JsonNode))]
internal partial class AppJson : JsonSerializerContext;
