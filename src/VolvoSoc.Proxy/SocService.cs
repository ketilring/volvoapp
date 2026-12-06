using System.Text.Json.Serialization;
using VolvoSoc;

namespace VolvoSoc.Proxy;

public sealed class ProxySettings
{
    public string ApiKey { get; set; } = "";
    public int CacheMinutes { get; set; } = 5;
    /// <summary>Second key required (X-Command-Key) for commands that act on the car. Empty disables commands.</summary>
    public string CommandKey { get; set; } = "";
    public int ClimateMinutes { get; set; } = 30;
    public int CommandMinIntervalSeconds { get; set; } = 30;
    public int CommandsPerHour { get; set; } = 10;
    public int WeatherCacheMinutes { get; set; } = 30;
    public int CarPositionCacheMinutes { get; set; } = 5;
    /// <summary>Shown on the Info page when Volvo's vehicle details (conve:vehicle_relation) aren't available.</summary>
    public string ModelName { get; set; } = "XC40 Recharge";
    public string MetUserAgent { get; set; } = "VolvoSocProxy/1.0 (+https://github.com/ketilring/volvoapp)";
}

public sealed record SocResponse(
    [property: JsonPropertyName("soc")] int? Soc,
    [property: JsonPropertyName("rangeKm")] int? RangeKm,
    [property: JsonPropertyName("charging")] string? Charging,
    [property: JsonPropertyName("connected")] bool? Connected,
    [property: JsonPropertyName("target")] int? Target,
    [property: JsonPropertyName("updatedAt")] DateTimeOffset? UpdatedAt,
    [property: JsonPropertyName("stale"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] bool Stale = false)
{
    public static SocResponse From(EnergyState e)
    {
        static int? Round(double? d) => d is null ? null : (int)Math.Round(d.Value);
        var conn = e.Connection?.Text;
        return new SocResponse(
            Round(e.BatteryChargeLevel?.Number),
            Round(e.Range?.Number),
            e.ChargingStatus?.Text,
            conn is null ? null : conn.Equals("CONNECTED", StringComparison.OrdinalIgnoreCase),
            Round(e.TargetBatteryChargeLevel?.Number),
            e.BatteryChargeLevel?.Time);
    }
}

/// <summary>Fetches the energy state from Volvo with an in-memory cache and a stale fallback on errors.</summary>
public sealed class SocService(VolvoSettings settings, VolvoClient client, ProxySettings proxy, ILogger<SocService> log)
{
    readonly SemaphoreSlim _lock = new(1, 1);
    SocResponse? _cached;
    DateTimeOffset _fetchedAt;
    string? _vin = string.IsNullOrWhiteSpace(settings.Vin) ? null : settings.Vin.Trim();

    public async Task<SocResponse> GetAsync()
    {
        var ttl = TimeSpan.FromMinutes(proxy.CacheMinutes);
        if (_cached is not null && DateTimeOffset.UtcNow - _fetchedAt < ttl) return _cached;

        await _lock.WaitAsync();
        try
        {
            if (_cached is not null && DateTimeOffset.UtcNow - _fetchedAt < ttl) return _cached;
            try
            {
                _vin ??= await client.GetFirstVinAsync();
                var state = await client.GetEnergyStateAsync(_vin);
                _cached = SocResponse.From(state);
                _fetchedAt = DateTimeOffset.UtcNow;
                return _cached;
            }
            catch (Exception ex) when (_cached is not null)
            {
                log.LogWarning("Volvo fetch failed, serving stale data: {Message}", ex.Message);
                return _cached with { Stale = true };
            }
        }
        finally
        {
            _lock.Release();
        }
    }
}
