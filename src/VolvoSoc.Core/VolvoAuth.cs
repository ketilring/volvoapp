using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;

namespace VolvoSoc;

public sealed class VolvoAuth
{
    // New Volvo ID IAM (Keycloak). Legacy "dc-" clients still use the old PingFederate endpoints.
    const string NewAuthorizeUrl = "https://auth.volvocars.com/realms/volvocars/protocol/openid-connect/auth";
    const string NewTokenUrl = "https://auth.volvocars.com/realms/volvocars/protocol/openid-connect/token";
    const string LegacyAuthorizeUrl = "https://volvoid.eu.volvocars.com/as/authorization.oauth2";
    const string LegacyTokenUrl = "https://volvoid.eu.volvocars.com/as/token.oauth2";

    bool IsLegacyClient => _s.ClientId.StartsWith("dc-", StringComparison.OrdinalIgnoreCase);
    string AuthorizeUrl => IsLegacyClient ? LegacyAuthorizeUrl : NewAuthorizeUrl;
    string TokenUrl => IsLegacyClient ? LegacyTokenUrl : NewTokenUrl;

    readonly VolvoSettings _s;
    readonly HttpClient _http;
    readonly bool _interactive;
    readonly SemaphoreSlim _lock = new(1, 1);
    TokenSet? _tokens;

    /// <param name="interactive">When false (server use), never start a browser login; throw instead.</param>
    public VolvoAuth(VolvoSettings settings, HttpClient http, bool interactive = true)
    {
        _s = settings;
        _http = http;
        _interactive = interactive;
    }

    string TokenPath => _s.ResolvedTokenPath;

    public bool HasTokens => File.Exists(TokenPath);

    public async Task<string> GetAccessTokenAsync(bool forceRefresh = false)
    {
        await _lock.WaitAsync();
        try
        {
            _tokens ??= Load();
            if (_tokens is null)
            {
                await LoginOrThrowAsync("No Volvo tokens found at the configured token path; seed tokens.json first.");
            }
            else if (forceRefresh || _tokens.ExpiresAt < DateTimeOffset.UtcNow.AddSeconds(60))
            {
                await RefreshAsync();
            }
            return _tokens!.AccessToken;
        }
        finally
        {
            _lock.Release();
        }
    }

    Task LoginOrThrowAsync(string reason) =>
        _interactive ? LoginAsync() : throw new InvalidOperationException(reason);

    public static (string Verifier, string Challenge) CreatePkce()
    {
        static string B64Url(byte[] b) => Convert.ToBase64String(b).TrimEnd('=').Replace('+', '-').Replace('/', '_');
        var verifier = B64Url(System.Security.Cryptography.RandomNumberGenerator.GetBytes(32));
        var challenge = B64Url(System.Security.Cryptography.SHA256.HashData(Encoding.ASCII.GetBytes(verifier)));
        return (verifier, challenge);
    }

    public string BuildAuthorizeUrl(string clientId, string state, string challenge) =>
        $"{AuthorizeUrl}?response_type=code&client_id={Uri.EscapeDataString(clientId)}" +
        $"&redirect_uri={Uri.EscapeDataString(_s.RedirectUri)}&scope={Uri.EscapeDataString(_s.Scopes)}&state={state}" +
        $"&code_challenge={challenge}&code_challenge_method=S256&prompt=login";

    public async Task<string> CheckAuthorizeUrlAsync()
    {
        var (_, challenge) = CreatePkce();
        using var handler = new HttpClientHandler { AllowAutoRedirect = false };
        using var http = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(30) };
        using var resp = await http.GetAsync(BuildAuthorizeUrl(_s.ClientId, Guid.NewGuid().ToString("N"), challenge));
        var body = await resp.Content.ReadAsStringAsync();
        var loc = resp.Headers.Location?.ToString();
        if (loc is not null && loc.Contains("error=", StringComparison.OrdinalIgnoreCase))
            return $"Rejected: HTTP {(int)resp.StatusCode}, redirect error: {loc[(loc.IndexOf("error=", StringComparison.OrdinalIgnoreCase))..]}";
        if (body.Contains("Invalid Request", StringComparison.OrdinalIgnoreCase))
            return $"Rejected: HTTP {(int)resp.StatusCode}, 'Invalid Request' page";
        if (!resp.IsSuccessStatusCode && (int)resp.StatusCode >= 400)
        {
            var text = System.Text.RegularExpressions.Regex.Replace(
                System.Text.RegularExpressions.Regex.Replace(body, "<(script|style)[^>]*>.*?</\\1>", " ", System.Text.RegularExpressions.RegexOptions.Singleline | System.Text.RegularExpressions.RegexOptions.IgnoreCase),
                "<[^>]+>|\\s+", " ").Trim();
            return $"Rejected: HTTP {(int)resp.StatusCode}: {(text.Length > 300 ? text[..300] : text)}";
        }
        return $"Accepted (no error detected): HTTP {(int)resp.StatusCode}" + (loc is null ? "" : ", redirects to login");
    }

    public async Task LoginAsync()
    {
        var state = Guid.NewGuid().ToString("N");
        var (verifier, challenge) = CreatePkce();
        var url = BuildAuthorizeUrl(_s.ClientId, state, challenge);

        var id = _s.ClientId;
        var masked = id.Length > 8 ? id[..4] + new string('*', id.Length - 8) + id[^4..] : new string('*', id.Length);
        Console.WriteLine("Authorize request:");
        Console.WriteLine($"  client_id:    {masked}");
        Console.WriteLine($"  redirect_uri: {_s.RedirectUri}");
        Console.WriteLine($"  scope:        {_s.Scopes}");
        Console.WriteLine($"  URL:          {BuildAuthorizeUrl(masked, state, challenge)}");
        Console.WriteLine();
        Console.WriteLine("If Volvo shows \"Invalid Request\" or an error, check:");
        Console.WriteLine($"  - endpoint: {AuthorizeUrl} (new 'vid-' clients only work on auth.volvocars.com; 'dc-' clients use the legacy volvoid.eu endpoint)");
        Console.WriteLine($"  - error=invalid_scope: a scope isn't enabled for this client; adjust Volvo:Scopes (default '{VolvoSettings.DefaultScopes}')");
        Console.WriteLine("  - redirect_uri must match the portal registration exactly (scheme, host, path, trailing slash)");
        Console.WriteLine("  - Volvo:ClientId must be the Client ID (not the VCC API key); PKCE S256 is sent automatically");
        Console.WriteLine();
        Console.WriteLine("Opening browser to log in with your Volvo ID (the real client_id is used there).");
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); }
        catch { Console.WriteLine("Browser launch failed. Open this URL manually:\n" + url); }

        var code = await WaitForCodeAsync(state);
        var tokens = await PostTokenAsync(new Dictionary<string, string>
        {
            ["grant_type"] = "authorization_code",
            ["code"] = code,
            ["redirect_uri"] = _s.RedirectUri,
            ["code_verifier"] = verifier,
        });
        Save(tokens);
    }

    string PendingPath => Path.Combine(Path.GetDirectoryName(TokenPath)!, "login-pending.json");

    /// <summary>Step 1 of a two-step login: opens the browser and saves state + PKCE verifier for <see cref="FinishLoginAsync"/>.</summary>
    public string StartLogin()
    {
        var state = Guid.NewGuid().ToString("N");
        var (verifier, challenge) = CreatePkce();
        Directory.CreateDirectory(Path.GetDirectoryName(PendingPath)!);
        File.WriteAllText(PendingPath, JsonSerializer.Serialize(new Dictionary<string, string> { ["state"] = state, ["verifier"] = verifier }));
        var url = BuildAuthorizeUrl(_s.ClientId, state, challenge);
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); }
        catch { Console.WriteLine("Browser launch failed; run 'login' for the interactive flow instead."); }
        return PendingPath;
    }

    /// <summary>Step 2: exchanges the code from the pasted redirect URL using the saved state + verifier.</summary>
    public async Task FinishLoginAsync(string callbackUrl)
    {
        if (!File.Exists(PendingPath)) throw new InvalidOperationException("No pending login; run 'login --start' first.");
        var pending = JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(PendingPath))!;
        var code = ParseCallback(callbackUrl.Trim().Trim('"'), pending["state"]);
        var tokens = await PostTokenAsync(new Dictionary<string, string>
        {
            ["grant_type"] = "authorization_code",
            ["code"] = code,
            ["redirect_uri"] = _s.RedirectUri,
            ["code_verifier"] = pending["verifier"],
        });
        Save(tokens);
        File.Delete(PendingPath);
    }

    async Task<string> WaitForCodeAsync(string expectedState)
    {
        var redirect = new Uri(_s.RedirectUri);
        string? callbackUrl = null;

        // Optional listener mode, only when the registered redirect URI is a plain-http loopback address.
        if (redirect.Scheme == Uri.UriSchemeHttp && redirect.IsLoopback)
        {
            try
            {
                using var listener = new HttpListener();
                listener.Prefixes.Add($"http://{redirect.Host}:{redirect.Port}{redirect.AbsolutePath.TrimEnd('/')}/");
                listener.Start();
                Console.WriteLine($"Waiting for redirect on {_s.RedirectUri} (2 min)...");
                var ctxTask = listener.GetContextAsync();
                if (await Task.WhenAny(ctxTask, Task.Delay(TimeSpan.FromMinutes(2))) == ctxTask)
                {
                    var ctx = await ctxTask;
                    callbackUrl = ctx.Request.Url!.ToString();
                    var body = Encoding.UTF8.GetBytes("<html><body>Login complete. You can close this tab.</body></html>");
                    ctx.Response.ContentType = "text/html";
                    await ctx.Response.OutputStream.WriteAsync(body);
                    ctx.Response.Close();
                }
            }
            catch (Exception ex)
            {
                Console.WriteLine("Listener failed: " + ex.Message);
            }
        }

        if (callbackUrl is null)
        {
            Console.WriteLine($"After logging in, the browser goes to {_s.RedirectUri} (the page may show an error/404; that is fine).");
            Console.Write("Paste the full URL from the address bar (or just the code): ");
            callbackUrl = Console.ReadLine()?.Trim();
        }
        if (string.IsNullOrEmpty(callbackUrl)) throw new InvalidOperationException("No authorization code received.");
        return ParseCallback(callbackUrl, expectedState);
    }

    static string ParseCallback(string callbackUrl, string expectedState)
    {
        if (!callbackUrl.Contains('?') && !callbackUrl.Contains('='))
            return callbackUrl;

        var queryString = callbackUrl[(callbackUrl.IndexOf('?') + 1)..];
        var hash = queryString.IndexOf('#');
        if (hash >= 0) queryString = queryString[..hash];
        var query = ParseQuery(queryString);
        if (query.TryGetValue("error", out var err))
            throw new InvalidOperationException($"Authorization failed: {err} {query.GetValueOrDefault("error_description")}");
        if (!query.TryGetValue("state", out var st) || st != expectedState)
            throw new InvalidOperationException("State missing or mismatching; aborting.");
        return query.TryGetValue("code", out var code) ? code : throw new InvalidOperationException("No code in redirect URL.");
    }

    static Dictionary<string, string> ParseQuery(string q) =>
        q.Split('&', StringSplitOptions.RemoveEmptyEntries)
         .Select(p => p.Split('=', 2))
         .ToDictionary(p => WebUtility.UrlDecode(p[0]), p => p.Length > 1 ? WebUtility.UrlDecode(p[1]) : "");

    async Task RefreshAsync()
    {
        if (string.IsNullOrEmpty(_tokens?.RefreshToken))
        {
            await LoginOrThrowAsync("No refresh token available; re-seed tokens.json.");
            return;
        }
        try
        {
            var t = await PostTokenAsync(new Dictionary<string, string>
            {
                ["grant_type"] = "refresh_token",
                ["refresh_token"] = _tokens.RefreshToken,
            });
            t.RefreshToken ??= _tokens.RefreshToken;
            Save(t);
        }
        catch (HttpRequestException ex) when (_interactive)
        {
            Console.WriteLine("Refresh failed (" + ex.Message + "); logging in again.");
            await LoginAsync();
        }
    }

    async Task<TokenSet> PostTokenAsync(Dictionary<string, string> form)
    {
        using var req = new HttpRequestMessage(HttpMethod.Post, TokenUrl) { Content = new FormUrlEncodedContent(form) };
        var basic = Convert.ToBase64String(Encoding.UTF8.GetBytes($"{_s.ClientId}:{_s.ClientSecret}"));
        req.Headers.Authorization = new AuthenticationHeaderValue("Basic", basic);
        using var resp = await _http.SendAsync(req);
        var json = await resp.Content.ReadAsStringAsync();
        if (!resp.IsSuccessStatusCode)
            throw new HttpRequestException($"Token endpoint returned {(int)resp.StatusCode}: {json}");
        var t = JsonSerializer.Deserialize<TokenSet>(json)!;
        t.ExpiresAt = DateTimeOffset.UtcNow.AddSeconds(t.ExpiresIn);
        return t;
    }

    void Save(TokenSet t)
    {
        _tokens = t;
        Directory.CreateDirectory(Path.GetDirectoryName(TokenPath)!);
        // Refresh tokens rotate; write atomically so a crash never leaves a half-written file.
        var tmp = TokenPath + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(t, new JsonSerializerOptions { WriteIndented = true }));
        File.Move(tmp, TokenPath, overwrite: true);
    }

    TokenSet? Load()
    {
        try { return File.Exists(TokenPath) ? JsonSerializer.Deserialize<TokenSet>(File.ReadAllText(TokenPath)) : null; }
        catch { return null; }
    }

    public void Logout()
    {
        _tokens = null;
        if (File.Exists(TokenPath)) File.Delete(TokenPath);
    }
}
