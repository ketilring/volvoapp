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
builder.Services.AddSingleton(new HttpClient { Timeout = TimeSpan.FromSeconds(30) });
builder.Services.AddSingleton(sp => new VolvoAuth(volvo, sp.GetRequiredService<HttpClient>(), interactive: false));
builder.Services.AddSingleton<VolvoClient>();
builder.Services.AddSingleton<SocService>();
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

app.Run();
