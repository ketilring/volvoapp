using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;
using VolvoSoc;

namespace VolvoSoc.Proxy;

/// <summary>
/// Persisted climatisation state. The Volvo v2 API cannot report whether climatisation is running,
/// so "on" is an estimate: last successful start + ClimateMinutes, cleared by a successful stop.
/// </summary>
public sealed class ClimateState
{
    public string Status { get; set; } = "off"; // off | on | starting | stopping
    public DateTimeOffset? EndsAt { get; set; }
    public string? LastCommand { get; set; }
    public DateTimeOffset? LastCommandAt { get; set; }
    public string? LastResult { get; set; }
    public List<DateTimeOffset> CommandLog { get; set; } = new();
    public double? Lat { get; set; }
    public double? Lon { get; set; }
}

public sealed record ClimateResponse(
    [property: JsonPropertyName("state")] string State,
    [property: JsonPropertyName("minutesLeft")] int? MinutesLeft,
    [property: JsonPropertyName("endsAt")] DateTimeOffset? EndsAt,
    [property: JsonPropertyName("lastCommand")] string? LastCommand,
    [property: JsonPropertyName("lastCommandAt")] DateTimeOffset? LastCommandAt,
    [property: JsonPropertyName("lastResult")] string? LastResult,
    [property: JsonPropertyName("outdoorC")] double? OutdoorC,
    [property: JsonPropertyName("estimated")] bool Estimated = true);

public enum CommandOutcome { Accepted, Duplicate, RateLimited, Busy }

public sealed class ClimateService(
    VolvoSettings settings, VolvoClient client, ProxySettings proxy, WeatherService weather, ILogger<ClimateService> log)
{
    static readonly TimeSpan PendingTimeout = TimeSpan.FromMinutes(3);
    static readonly JsonSerializerOptions Json = new() { WriteIndented = true };

    readonly object _gate = new();
    readonly string _path = Path.Combine(Path.GetDirectoryName(settings.ResolvedTokenPath)!, "climate.json");
    ClimateState? _state;
    string? _vin = string.IsNullOrWhiteSpace(settings.Vin) ? null : settings.Vin.Trim();

    public async Task<ClimateResponse> GetAsync(double? lat, double? lon)
    {
        ClimateState s;
        lock (_gate)
        {
            s = Load();
            if (lat is not null && lon is not null)
            {
                var (rl, ro) = (Math.Round(lat.Value, 2), Math.Round(lon.Value, 2));
                if (rl != s.Lat || ro != s.Lon) { s.Lat = rl; s.Lon = ro; Save(s); }
            }
            Normalize(s);
        }
        // Prefer the car's own position; fall back to the watch position when the Location API is unavailable.
        var pos = await GetCarPositionAsync() ?? (s.Lat is { } la && s.Lon is { } lo ? (la, lo) : ((double, double)?)null);
        var temp = pos is { } p ? await weather.GetAirTemperatureAsync(p.Item1, p.Item2) : null;
        return ToResponse(s, temp);
    }

    // In memory only: coordinates are never written to disk or logs.
    (double Lat, double Lon)? _carPos;
    DateTimeOffset _carPosAt;
    DateTimeOffset _carPosFailedAt;
    readonly SemaphoreSlim _posLock = new(1, 1);

    public async Task<(double, double)?> GetCarPositionAsync()
    {
        await _posLock.WaitAsync();
        try
        {
            var now = DateTimeOffset.UtcNow;
            if (_carPos is not null && now - _carPosAt < TimeSpan.FromMinutes(proxy.CarPositionCacheMinutes)) return _carPos;
            if (now - _carPosFailedAt < TimeSpan.FromMinutes(5)) return _carPos;
            try
            {
                using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(10));
                _vin ??= await client.GetFirstVinAsync();
                _carPos = await client.GetLocationAsync(_vin).WaitAsync(cts.Token);
                _carPosAt = now;
            }
            catch (Exception ex)
            {
                _carPosFailedAt = now;
                log.LogWarning("Car position unavailable, using watch position: {Message}", ex.Message.Length > 120 ? ex.Message[..120] : ex.Message);
            }
            return _carPos;
        }
        finally
        {
            _posLock.Release();
        }
    }

    /// <summary>Queues a start/stop command. The car round-trip takes 10–60 s, so callers poll GET /climate.</summary>
    public (CommandOutcome Outcome, ClimateResponse State) Command(bool start, string caller)
    {
        var name = start ? "start" : "stop";
        lock (_gate)
        {
            var s = Load();
            Normalize(s);
            var now = DateTimeOffset.UtcNow;

            if (s.Status is "starting" or "stopping")
                return (CommandOutcome.Busy, ToResponse(s, null));
            if (start && s.Status == "on" && s.LastCommand == "start" && now - s.LastCommandAt < TimeSpan.FromSeconds(60))
                return (CommandOutcome.Duplicate, ToResponse(s, null));

            s.CommandLog.RemoveAll(t => now - t > TimeSpan.FromHours(1));
            if (s.CommandLog.Count >= proxy.CommandsPerHour ||
                (s.CommandLog.Count > 0 && now - s.CommandLog.Max() < TimeSpan.FromSeconds(proxy.CommandMinIntervalSeconds)))
            {
                log.LogWarning("Climate {Command} from {Caller} rate limited", name, caller);
                return (CommandOutcome.RateLimited, ToResponse(s, null));
            }

            s.CommandLog.Add(now);
            s.Status = start ? "starting" : "stopping";
            s.LastCommand = name;
            s.LastCommandAt = now;
            s.LastResult = null;
            Save(s);
            log.LogInformation("Climate {Command} requested by {Caller}", name, caller);
            _ = Task.Run(() => RunAsync(start));
            return (CommandOutcome.Accepted, ToResponse(s, null));
        }
    }

    async Task RunAsync(bool start)
    {
        string result;
        try
        {
            _vin ??= await client.GetFirstVinAsync();
            var r = await client.ClimatizationAsync(_vin, start);
            result = r.Succeeded ? "COMPLETED" : r.InvokeStatus;
            log.LogInformation("Climate {Command} -> {Status} {Message}", start ? "start" : "stop", r.InvokeStatus, r.Message);
        }
        catch (Exception ex)
        {
            result = ex.Message.Contains(" 403", StringComparison.Ordinal) ? "FORBIDDEN" : "ERROR";
            log.LogError("Climate {Command} failed: {Message}", start ? "start" : "stop", ex.Message);
        }

        lock (_gate)
        {
            var s = Load();
            s.LastResult = result;
            if (result == "COMPLETED")
            {
                s.Status = start ? "on" : "off";
                s.EndsAt = start ? DateTimeOffset.UtcNow.AddMinutes(proxy.ClimateMinutes) : null;
            }
            else
            {
                s.Status = s.EndsAt > DateTimeOffset.UtcNow ? "on" : "off";
            }
            Save(s);
        }
    }

    void Normalize(ClimateState s)
    {
        var now = DateTimeOffset.UtcNow;
        // A pending command left behind by a restarted replica never completes.
        if (s.Status is "starting" or "stopping" && now - (s.LastCommandAt ?? now) > PendingTimeout)
        {
            s.Status = s.EndsAt > now ? "on" : "off";
            s.LastResult ??= "TIMEOUT";
        }
        if (s.Status == "on" && !(s.EndsAt > now))
        {
            s.Status = "off";
            s.EndsAt = null;
        }
    }

    static ClimateResponse ToResponse(ClimateState s, double? temp)
    {
        int? left = s.Status == "on" && s.EndsAt is { } e
            ? Math.Max(1, (int)Math.Ceiling((e - DateTimeOffset.UtcNow).TotalMinutes))
            : null;
        return new ClimateResponse(s.Status, left, s.Status == "on" ? s.EndsAt : null,
            s.LastCommand, s.LastCommandAt, s.LastResult, temp);
    }

    ClimateState Load()
    {
        if (_state is not null) return _state;
        try
        {
            if (File.Exists(_path))
                _state = JsonSerializer.Deserialize<ClimateState>(File.ReadAllText(_path));
        }
        catch (Exception ex)
        {
            log.LogWarning("Could not read climate.json: {Message}", ex.Message);
        }
        return _state ??= new ClimateState();
    }

    void Save(ClimateState s)
    {
        _state = s;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(_path)!);
            File.WriteAllText(_path, JsonSerializer.Serialize(s, Json));
        }
        catch (Exception ex)
        {
            log.LogWarning("Could not write climate.json: {Message}", ex.Message);
        }
    }
}

/// <summary>Outdoor air temperature from MET Norway (api.met.no), cached per rounded coordinate.</summary>
public sealed class WeatherService(HttpClient http, ProxySettings proxy, ILogger<WeatherService> log)
{
    readonly Dictionary<string, (double? Temp, DateTimeOffset At)> _cache = new();
    readonly SemaphoreSlim _lock = new(1, 1);

    public async Task<double?> GetAirTemperatureAsync(double lat, double lon)
    {
        var key = string.Create(CultureInfo.InvariantCulture, $"{lat:0.00},{lon:0.00}");
        await _lock.WaitAsync();
        try
        {
            if (_cache.TryGetValue(key, out var c) && DateTimeOffset.UtcNow - c.At < TimeSpan.FromMinutes(proxy.WeatherCacheMinutes))
                return c.Temp;

            var url = string.Create(CultureInfo.InvariantCulture,
                $"https://api.met.no/weatherapi/locationforecast/2.0/compact?lat={lat:0.00}&lon={lon:0.00}");
            using var req = new HttpRequestMessage(HttpMethod.Get, url);
            req.Headers.TryAddWithoutValidation("User-Agent", proxy.MetUserAgent);
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(8));
            using var resp = await http.SendAsync(req, cts.Token);
            if (!resp.IsSuccessStatusCode)
            {
                log.LogWarning("met.no returned {Status}", (int)resp.StatusCode);
                return c.Temp;
            }
            using var doc = await JsonDocument.ParseAsync(await resp.Content.ReadAsStreamAsync(cts.Token), cancellationToken: cts.Token);
            double? temp = null;
            var series = doc.RootElement.GetProperty("properties").GetProperty("timeseries");
            if (series.GetArrayLength() > 0)
                temp = series[0].GetProperty("data").GetProperty("instant").GetProperty("details").GetProperty("air_temperature").GetDouble();
            _cache[key] = (temp, DateTimeOffset.UtcNow);
            return temp;
        }
        catch (Exception ex)
        {
            log.LogWarning("met.no lookup failed: {Message}", ex.Message);
            return _cache.TryGetValue(key, out var c) ? c.Temp : null;
        }
        finally
        {
            _lock.Release();
        }
    }
}
