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

    public Task<EnergyState> GetEnergyStateAsync(string vin) =>
        GetAsync<EnergyState>($"/energy/v2/vehicles/{vin}/state", EnergyAccept);

    async Task<T> GetAsync<T>(string path, string accept)
    {
        for (var attempt = 0; ; attempt++)
        {
            var token = await _auth.GetAccessTokenAsync(forceRefresh: attempt > 0);
            using var req = new HttpRequestMessage(HttpMethod.Get, Base + path);
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            req.Headers.Add("vcc-api-key", _s.VccApiKey);
            req.Headers.Accept.ParseAdd(accept);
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
