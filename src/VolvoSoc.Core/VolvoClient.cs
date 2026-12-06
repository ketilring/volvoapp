using System.Net;
using System.Net.Http.Headers;
using System.Text.Json;

namespace VolvoSoc;

public sealed class VolvoClient
{
    const string Base = "https://api.volvocars.com";
    const string EnergyAccept = "application/json";

    readonly VolvoSettings _s;
    readonly VolvoAuth _auth;
    readonly HttpClient _http;

    public VolvoClient(VolvoSettings s, VolvoAuth auth, HttpClient http)
    {
        _s = s;
        _auth = auth;
        _http = http;
    }

    public async Task<string> GetFirstVinAsync()
    {
        var list = await GetAsync<VehicleList>("/connected-vehicle/v2/vehicles", "application/json");
        return list.Data.FirstOrDefault()?.Vin ?? throw new InvalidOperationException("No vehicles linked to this Volvo ID.");
    }

    public async Task<VehicleDetails?> GetVehicleAsync(string vin) =>
        (await GetAsync<VehicleDetailsResponse>($"/connected-vehicle/v2/vehicles/{vin}", "application/json")).Data;

    public Task<EnergyState> GetEnergyStateAsync(string vin) =>
        GetAsync<EnergyState>($"/energy/v2/vehicles/{vin}/state", EnergyAccept);

    /// <summary>Sends climatization-start or climatization-stop. Returns the car's invokeStatus (e.g. COMPLETED, REJECTED).</summary>
    public async Task<CommandResult> ClimatizationAsync(string vin, bool start)
    {
        var cmd = start ? "climatization-start" : "climatization-stop";
        var r = await SendAsync<CommandResponse>(HttpMethod.Post, $"/connected-vehicle/v2/vehicles/{vin}/commands/{cmd}", "application/json", "{}");
        return r.Data ?? new CommandResult { InvokeStatus = "UNKNOWN" };
    }

    /// <summary>Doors, hood, tailgate, tank lid and centralLock. Keys are Volvo's field names.</summary>
    public async Task<Dictionary<string, CvField>> GetDoorsAsync(string vin) =>
        (await GetAsync<CvData>($"/connected-vehicle/v2/vehicles/{vin}/doors", "application/json")).Data ?? new();

    /// <summary>Windows and sunroof. Keys are Volvo's field names.</summary>
    public async Task<Dictionary<string, CvField>> GetWindowsAsync(string vin) =>
        (await GetAsync<CvData>($"/connected-vehicle/v2/vehicles/{vin}/windows", "application/json")).Data ?? new();

    /// <summary>Last known position of the car (Location API, scope location:read). GeoJSON order is [lon, lat, alt].</summary>
    public async Task<(double Lat, double Lon)> GetLocationAsync(string vin)
    {
        var r = await GetAsync<LocationResponse>($"/location/v1/vehicles/{vin}/location", "application/json");
        var c = r.Data?.Geometry?.Coordinates;
        if (c is null || c.Length < 2) throw new InvalidOperationException("Location response had no coordinates.");
        return (c[1], c[0]);
    }

    /// <summary>Flashes the exterior lights.</summary>
    public async Task<CommandResult> FlashAsync(string vin)
    {
        var r = await SendAsync<CommandResponse>(HttpMethod.Post, $"/connected-vehicle/v2/vehicles/{vin}/commands/flash", "application/json", "{}");
        return r.Data ?? new CommandResult { InvokeStatus = "UNKNOWN" };
    }

    Task<T> GetAsync<T>(string path, string accept) => SendAsync<T>(HttpMethod.Get, path, accept, null);

    async Task<T> SendAsync<T>(HttpMethod method, string path, string accept, string? jsonBody)
    {
        for (var attempt = 0; ; attempt++)
        {
            var token = await _auth.GetAccessTokenAsync(forceRefresh: attempt > 0);
            using var req = new HttpRequestMessage(method, Base + path);
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            req.Headers.Add("vcc-api-key", _s.VccApiKey);
            req.Headers.Accept.ParseAdd(accept);
            if (jsonBody is not null)
                req.Content = new StringContent(jsonBody, System.Text.Encoding.UTF8, "application/json");
            using var resp = await _http.SendAsync(req);
            var body = await resp.Content.ReadAsStringAsync();

            if (resp.StatusCode == HttpStatusCode.Unauthorized && attempt == 0) continue;
            if (resp.StatusCode == HttpStatusCode.TooManyRequests)
                throw new HttpRequestException("Rate limited (429): max 100 requests/minute.");
            if (!resp.IsSuccessStatusCode)
                throw new HttpRequestException($"{path} returned {(int)resp.StatusCode}: {body}");
            return JsonSerializer.Deserialize<T>(body)!;
        }
    }
}
