using System.Text.Json.Serialization;
using VolvoSoc;

namespace VolvoSoc.Proxy;

public sealed record StatusResponse(
    [property: JsonPropertyName("locked")] bool? Locked,
    [property: JsonPropertyName("openDoors")] List<string>? OpenDoors,
    [property: JsonPropertyName("openWindows")] List<string>? OpenWindows,
    [property: JsonPropertyName("updatedAt")] DateTimeOffset? UpdatedAt,
    [property: JsonPropertyName("lastFlashAt")] DateTimeOffset? LastFlashAt,
    [property: JsonPropertyName("lastFlashResult")] string? LastFlashResult);

public sealed record FlashResponse(
    [property: JsonPropertyName("result")] string Result,
    [property: JsonPropertyName("at")] DateTimeOffset At);

/// <summary>Lock/doors/windows (cached briefly) and the flash command.</summary>
public sealed class StatusService(VolvoSettings settings, VolvoClient client, ProxySettings proxy, ILogger<StatusService> log)
{
    static readonly TimeSpan CacheFor = TimeSpan.FromSeconds(60);

    readonly SemaphoreSlim _fetch = new(1, 1);
    readonly object _gate = new();
    readonly List<DateTimeOffset> _flashLog = new();
    string? _vin = string.IsNullOrWhiteSpace(settings.Vin) ? null : settings.Vin.Trim();
    StatusResponse? _cached;
    DateTimeOffset _cachedAt;
    DateTimeOffset? _lastFlashAt;
    string? _lastFlashResult;

    public async Task<StatusResponse> GetAsync()
    {
        await _fetch.WaitAsync();
        try
        {
            if (_cached is null || DateTimeOffset.UtcNow - _cachedAt > CacheFor)
            {
                _vin ??= await client.GetFirstVinAsync();
                // Fetched separately: /doors (incl. centralLock) may need a scope this client lacks.
                var doorsTask = TryAsync("doors", client.GetDoorsAsync(_vin));
                var windowsTask = TryAsync("windows", client.GetWindowsAsync(_vin));
                var (doors, windows) = (await doorsTask, await windowsTask);
                if (doors is null && windows is null) throw new InvalidOperationException("Doors and windows unavailable.");
                var s = CarStatus.From(doors, windows);
                _cached = new StatusResponse(s.Locked, doors is null ? null : s.OpenDoors,
                    windows is null ? null : s.OpenWindows, s.UpdatedAt, null, null);
                _cachedAt = DateTimeOffset.UtcNow;
            }
        }
        finally
        {
            _fetch.Release();
        }
        lock (_gate)
            return _cached with { LastFlashAt = _lastFlashAt, LastFlashResult = _lastFlashResult };
    }

    async Task<Dictionary<string, CvField>?> TryAsync(string what, Task<Dictionary<string, CvField>> task)
    {
        try { return await task; }
        catch (Exception ex)
        {
            log.LogWarning("Failed to get {What}: {Message}", what, ex.Message);
            return null;
        }
    }

    /// <summary>Flashes the lights; waits for the car's answer. Returns null when rate limited.</summary>
    public async Task<FlashResponse?> FlashAsync(string caller)
    {
        var now = DateTimeOffset.UtcNow;
        lock (_gate)
        {
            _flashLog.RemoveAll(t => now - t > TimeSpan.FromHours(1));
            if (_flashLog.Count >= proxy.CommandsPerHour ||
                (_flashLog.Count > 0 && now - _flashLog.Max() < TimeSpan.FromSeconds(proxy.CommandMinIntervalSeconds)))
            {
                log.LogWarning("Flash from {Caller} rate limited", caller);
                return null;
            }
            _flashLog.Add(now);
        }
        log.LogInformation("Flash requested by {Caller}", caller);
        string result;
        try
        {
            _vin ??= await client.GetFirstVinAsync();
            var r = await client.FlashAsync(_vin);
            result = r.Succeeded ? "COMPLETED" : r.InvokeStatus;
            log.LogInformation("Flash -> {Status} {Message}", r.InvokeStatus, r.Message);
        }
        catch (Exception ex)
        {
            result = ex.Message.Contains(" 403", StringComparison.Ordinal) ? "FORBIDDEN" : "ERROR";
            log.LogError("Flash failed: {Message}", ex.Message);
        }
        lock (_gate)
        {
            _lastFlashAt = now;
            _lastFlashResult = result;
        }
        return new FlashResponse(result, now);
    }
}
