using System.Reflection;
using System.Text.Json.Serialization;
using VolvoSoc;

namespace VolvoSoc.Proxy;

public sealed record InfoResponse(
    [property: JsonPropertyName("model")] string? Model,
    [property: JsonPropertyName("modelYear")] int? ModelYear,
    [property: JsonPropertyName("vin")] string? Vin,
    [property: JsonPropertyName("batteryKwh")] double? BatteryKwh,
    [property: JsonPropertyName("lat")] double? Lat,
    [property: JsonPropertyName("lon")] double? Lon,
    [property: JsonPropertyName("updatedAt")] DateTimeOffset? UpdatedAt,
    [property: JsonPropertyName("proxyVersion")] string ProxyVersion,
    [property: JsonPropertyName("proxyCommit")] string ProxyCommit,
    [property: JsonPropertyName("api")] string Api);

/// <summary>Vehicle details (model, VIN) plus version info. Details are static, so they are cached for hours.</summary>
public sealed class InfoService(VolvoSettings settings, VolvoClient client, SocService soc, ClimateService climate, ProxySettings proxy, ILogger<InfoService> log)
{
    static readonly TimeSpan Ttl = TimeSpan.FromHours(6);
    readonly SemaphoreSlim _lock = new(1, 1);
    VehicleDetails? _details;
    DateTimeOffset _fetchedAt;
    DateTimeOffset _failedAt;

    // Bump by hand for feature releases; the last number is the GitHub Actions run number.
    const string BaseVersion = "1.2";

    public static string ProxyVersion { get; } = ResolveVersion();

    static string ResolveVersion()
    {
        var build = Environment.GetEnvironmentVariable("BUILD_NUMBER");
        return string.IsNullOrWhiteSpace(build) ? BaseVersion + ".0-dev" : BaseVersion + "." + build.Trim();
    }

    public static string Commit { get; } = ResolveCommit();

    static string ResolveCommit()
    {
        var sha = Environment.GetEnvironmentVariable("GIT_SHA")?.Trim();
        return string.IsNullOrEmpty(sha) ? "" : sha[..Math.Min(7, sha.Length)];
    }

    async Task<VehicleDetails?> GetDetailsAsync()
    {
        if (_details is not null && DateTimeOffset.UtcNow - _fetchedAt < Ttl) return _details;
        await _lock.WaitAsync();
        try
        {
            if (_details is not null && DateTimeOffset.UtcNow - _fetchedAt < Ttl) return _details;
            if (_details is null && DateTimeOffset.UtcNow - _failedAt < TimeSpan.FromMinutes(30)) return null;
            try
            {
                var vin = string.IsNullOrWhiteSpace(settings.Vin) ? await client.GetFirstVinAsync() : settings.Vin.Trim();
                _details = await client.GetVehicleAsync(vin);
                _fetchedAt = DateTimeOffset.UtcNow;
            }
            catch (Exception ex)
            {
                _failedAt = DateTimeOffset.UtcNow;
                log.LogWarning("Vehicle details fetch failed: {Message}", ex.Message);
            }
            return _details;
        }
        finally
        {
            _lock.Release();
        }
    }

    public async Task<InfoResponse> GetAsync()
    {
        var d = await GetDetailsAsync();
        DateTimeOffset? updated = null;
        try { updated = (await soc.GetAsync()).UpdatedAt; }
        catch (Exception ex) { log.LogWarning("Energy fetch for info failed: {Message}", ex.Message); }
        var pos = await climate.GetCarPositionAsync();
        // Vehicle details need conve:vehicle_relation, which the app may not have; fall back to configured values.
        var vin = d?.Vin ?? (string.IsNullOrWhiteSpace(settings.Vin) ? null : settings.Vin.Trim());
        return new InfoResponse(d?.Descriptions?.Model ?? proxy.ModelName, d?.ModelYear, vin, d?.BatteryCapacityKwh,
            pos?.Item1, pos?.Item2, updated,
            ProxyVersion, Commit, "Energy v2, Connected v2");
    }
}
