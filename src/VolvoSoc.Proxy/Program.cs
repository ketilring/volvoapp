using System.Security.Cryptography;
using System.Text;
using System.Threading.RateLimiting;
using Microsoft.AspNetCore.RateLimiting;
using VolvoSoc;
using VolvoSoc.Proxy;

var builder = WebApplication.CreateBuilder(args);

var volvo = builder.Configuration.GetSection("Volvo").Get<VolvoSettings>() ?? new VolvoSettings();
volvo.Validate();
var proxy = builder.Configuration.GetSection("Proxy").Get<ProxySettings>() ?? new ProxySettings();
if (proxy.ApiKey.Length < 16)
    throw new InvalidOperationException("Proxy:ApiKey must be set (at least 16 characters).");

builder.Services.AddSingleton(volvo);
builder.Services.AddSingleton(proxy);
// Climate commands wait for the car's round-trip, which can take up to a minute.
builder.Services.AddSingleton(new HttpClient { Timeout = TimeSpan.FromSeconds(90) });
builder.Services.AddSingleton(sp => new VolvoAuth(volvo, sp.GetRequiredService<HttpClient>(), interactive: false));
builder.Services.AddSingleton<VolvoClient>();
builder.Services.AddSingleton<SocService>();
builder.Services.AddSingleton<WeatherService>();
builder.Services.AddSingleton<ClimateService>();
builder.Services.AddSingleton<StatusService>();
builder.Services.AddSingleton<InfoService>();
builder.Services.AddRateLimiter(o =>
{
    o.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
    o.AddFixedWindowLimiter("soc", l => { l.PermitLimit = 30; l.Window = TimeSpan.FromMinutes(1); l.QueueLimit = 0; });
});

var app = builder.Build();
app.UseRateLimiter();

var expectedKey = Encoding.UTF8.GetBytes(proxy.ApiKey);
bool Authorized(HttpRequest req)
{
    var given = req.Headers["X-Api-Key"].FirstOrDefault() ?? req.Query["key"].FirstOrDefault();
    return given is not null && CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(given), expectedKey);
}

var commandKey = Encoding.UTF8.GetBytes(proxy.CommandKey);
var commandsEnabled = proxy.CommandKey.Length >= 16;
if (!commandsEnabled)
    app.Logger.LogWarning("Proxy:CommandKey is not set (min 16 characters); commands (climate, flash) are disabled.");
bool CommandAuthorized(HttpRequest req)
{
    var given = req.Headers["X-Command-Key"].FirstOrDefault();
    return commandsEnabled && given is not null &&
           CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(given), commandKey);
}

app.MapGet("/health", () => Results.Ok(new { status = "ok" }));

app.MapGet("/soc", async (HttpRequest req, SocService soc, ILogger<Program> log) =>
{
    if (!Authorized(req)) return Results.Unauthorized();
    try
    {
        return Results.Ok(await soc.GetAsync());
    }
    catch (Exception ex)
    {
        log.LogError("Failed to get SoC: {Message}", ex.Message);
        return Results.Json(new { error = "upstream_unavailable" }, statusCode: StatusCodes.Status502BadGateway);
    }
}).RequireRateLimiting("soc");

app.MapGet("/climate", async (HttpRequest req, double? lat, double? lon, ClimateService climate, ILogger<Program> log) =>
{
    if (!Authorized(req)) return Results.Unauthorized();
    if (lat is < -90 or > 90 || lon is < -180 or > 180) return Results.BadRequest(new { error = "bad_position" });
    try
    {
        return Results.Ok(await climate.GetAsync(lat, lon));
    }
    catch (Exception ex)
    {
        log.LogError("Failed to get climate state: {Message}", ex.Message);
        return Results.Json(new { error = "unavailable" }, statusCode: StatusCodes.Status502BadGateway);
    }
}).RequireRateLimiting("soc");

IResult ClimateCommand(HttpContext ctx, ClimateService climate, bool start)
{
    if (!Authorized(ctx.Request)) return Results.Unauthorized();
    if (!commandsEnabled) return Results.Json(new { error = "commands_disabled" }, statusCode: StatusCodes.Status503ServiceUnavailable);
    if (!CommandAuthorized(ctx.Request)) return Results.StatusCode(StatusCodes.Status403Forbidden);
    var caller = ctx.Connection.RemoteIpAddress?.ToString() ?? "?";
    var (outcome, state) = climate.Command(start, caller);
    return outcome switch
    {
        CommandOutcome.RateLimited => Results.Json(state, statusCode: StatusCodes.Status429TooManyRequests),
        CommandOutcome.Busy => Results.Json(state, statusCode: StatusCodes.Status409Conflict),
        CommandOutcome.Duplicate => Results.Ok(state),
        _ => Results.Json(state, statusCode: StatusCodes.Status202Accepted),
    };
}

app.MapPost("/climate/start", (HttpContext ctx, ClimateService c) => ClimateCommand(ctx, c, start: true));
app.MapPost("/climate/stop", (HttpContext ctx, ClimateService c) => ClimateCommand(ctx, c, start: false));

app.MapGet("/status", async (HttpRequest req, StatusService status, ILogger<Program> log) =>
{
    if (!Authorized(req)) return Results.Unauthorized();
    try
    {
        return Results.Ok(await status.GetAsync());
    }
    catch (Exception ex)
    {
        log.LogError("Failed to get status: {Message}", ex.Message);
        return Results.Json(new { error = "upstream_unavailable" }, statusCode: StatusCodes.Status502BadGateway);
    }
}).RequireRateLimiting("soc");

app.MapGet("/info", async (HttpRequest req, InfoService info, ILogger<Program> log) =>
{
    if (!Authorized(req)) return Results.Unauthorized();
    try
    {
        return Results.Ok(await info.GetAsync());
    }
    catch (Exception ex)
    {
        log.LogError("Failed to get info: {Message}", ex.Message);
        return Results.Json(new { error = "upstream_unavailable" }, statusCode: StatusCodes.Status502BadGateway);
    }
}).RequireRateLimiting("soc");

app.MapPost("/flash", async (HttpContext ctx, StatusService status) =>
{
    if (!Authorized(ctx.Request)) return Results.Unauthorized();
    if (!commandsEnabled) return Results.Json(new { error = "commands_disabled" }, statusCode: StatusCodes.Status503ServiceUnavailable);
    if (!CommandAuthorized(ctx.Request)) return Results.StatusCode(StatusCodes.Status403Forbidden);
    var r = await status.FlashAsync(ctx.Connection.RemoteIpAddress?.ToString() ?? "?");
    if (r is null) return Results.Json(new { error = "rate_limited" }, statusCode: StatusCodes.Status429TooManyRequests);
    return r.Result == "COMPLETED" ? Results.Ok(r) : Results.Json(r, statusCode: StatusCodes.Status502BadGateway);
});

app.Run();
