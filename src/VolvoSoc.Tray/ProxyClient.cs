using System.Net.Http.Json;
using System.Text.Json.Serialization;

namespace VolvoSoc.Tray;

public sealed record SocResponse(
    [property: JsonPropertyName("soc")] int? Soc,
    [property: JsonPropertyName("rangeKm")] int? RangeKm,
    [property: JsonPropertyName("charging")] string? Charging,
    [property: JsonPropertyName("connected")] bool? Connected,
    [property: JsonPropertyName("target")] int? Target,
    [property: JsonPropertyName("updatedAt")] DateTimeOffset? UpdatedAt,
    [property: JsonPropertyName("stale")] bool Stale = false)
{
    public string ChargingText => Charging?.ToUpperInvariant() switch
    {
        "CHARGING" => "Lader",
        "SCHEDULED" => "Planlagt lading",
        "DONE" => "Ferdig ladet",
        "IDLE" => "Lader ikke",
        "DISCHARGING" => "Utlader",
        "FAULT" or "ERROR" => "Ladefeil",
        null or "" => "Ukjent",
        var other => other[0] + other[1..].ToLowerInvariant(),
    };

    public string ConnectedText => Connected switch { true => "Kabel tilkoblet", false => "Ikke tilkoblet", null => "" };
}

public sealed class ProxyException(string message) : Exception(message)
{
    public static string Describe(Exception ex) => ex switch
    {
        ProxyException => ex.Message,
        TaskCanceledException or OperationCanceledException or TimeoutException => "Tidsavbrudd mot proxyen",
        HttpRequestException or IOException or System.Net.Sockets.SocketException => "Får ikke kontakt med proxyen",
        System.Text.Json.JsonException => "Ugyldig svar fra proxyen",
        UriFormatException or InvalidOperationException => "Ugyldig proxy-URL",
        _ => ex.Message,
    };
}

public sealed class ProxyClient(HttpClient http)
{
    public async Task<SocResponse> GetSocAsync(string baseUrl, string apiKey, CancellationToken ct = default)
    {
        using var req = new HttpRequestMessage(HttpMethod.Get, baseUrl.TrimEnd('/') + "/soc");
        req.Headers.Add("X-Api-Key", apiKey);
        using var res = await http.SendAsync(req, ct);
        if (!res.IsSuccessStatusCode)
            throw new ProxyException(res.StatusCode switch
            {
                System.Net.HttpStatusCode.Unauthorized => "Feil API-nøkkel (401)",
                System.Net.HttpStatusCode.TooManyRequests => "For mange forespørsler (429)",
                System.Net.HttpStatusCode.BadGateway => "Volvo-API-et er utilgjengelig (502)",
                var s => $"Feil fra proxyen (HTTP {(int)s})",
            });
        return await res.Content.ReadFromJsonAsync<SocResponse>(ct) ?? throw new ProxyException("Tomt svar fra proxyen");
    }
}
