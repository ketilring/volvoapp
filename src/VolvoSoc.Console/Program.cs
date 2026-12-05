using Microsoft.Extensions.Configuration;
using VolvoSoc;

var config = new ConfigurationBuilder()
    .AddUserSecrets(typeof(Program).Assembly)
    .AddEnvironmentVariables()
    .Build();
var settings = config.GetSection("Volvo").Get<VolvoSettings>() ?? new VolvoSettings();

var cmd = args.FirstOrDefault()?.ToLowerInvariant();
if (cmd is "-h" or "--help" or "help")
{
    Console.WriteLine("Usage: VolvoSoc.Console [status|login|logout|check|doors|flash|climate start|climate stop]\n  (default) status: print battery state; logs in automatically if needed\n  check: probe the authorize URL without logging in\n  climate start|stop: start or stop pre-climatisation (needs conve:climatization_start_stop)\n  doors: print raw door/lock and window values\n  flash: flash the exterior lights (needs conve:honk_flash)");
    return 0;
}

try
{
    if (cmd == "logout")
    {
        new VolvoAuth(settings, new HttpClient()).Logout();
        Console.WriteLine("Stored tokens removed.");
        return 0;
    }

    settings.Validate();
    using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(90) };
    var auth = new VolvoAuth(settings, http);

    if (cmd == "check")
    {
        Console.WriteLine(await auth.CheckAuthorizeUrlAsync());
        return 0;
    }

    if (cmd == "login")
    {
        if (args.ElementAtOrDefault(1) == "--start")
        {
            Console.WriteLine("Browser opened; pending login saved to " + auth.StartLogin());
            Console.WriteLine("After logging in, run: login --finish \"<URL from the address bar>\"");
            return 0;
        }
        if (args.ElementAtOrDefault(1) == "--finish")
        {
            await auth.FinishLoginAsync(args.ElementAtOrDefault(2) ?? throw new InvalidOperationException("Missing redirect URL."));
            Console.WriteLine("Login OK, tokens stored.");
            return 0;
        }
        await auth.LoginAsync();
        Console.WriteLine("Login OK, tokens stored.");
        return 0;
    }

    var client = new VolvoClient(settings, auth, http);
    await auth.GetAccessTokenAsync();
    string vin;
    if (!string.IsNullOrWhiteSpace(settings.Vin))
    {
        vin = settings.Vin.Trim();
    }
    else
    {
        try
        {
            vin = await client.GetFirstVinAsync();
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine("Could not get the vehicle list: " + ex.Message);
            Console.Error.WriteLine("Set your VIN instead: dotnet user-secrets set \"Volvo:Vin\" \"<your VIN>\" --project src\\VolvoSoc.Console");
            Console.Error.WriteLine("(or enable the conve:vehicle_relation scope in the portal and add it to Volvo:Scopes).");
            return 1;
        }
    }

    if (cmd == "climate")
    {
        var action = args.ElementAtOrDefault(1)?.ToLowerInvariant();
        if (action is not ("start" or "stop"))
        {
            Console.Error.WriteLine("Usage: VolvoSoc.Console climate start|stop");
            return 2;
        }
        Console.WriteLine($"Sending climatization-{action} (can take up to a minute)...");
        var r = await client.ClimatizationAsync(vin, action == "start");
        Console.WriteLine($"invokeStatus: {r.InvokeStatus}{(string.IsNullOrEmpty(r.Message) ? "" : " – " + r.Message)}");
        return r.Succeeded ? 0 : 1;
    }

    if (cmd == "flash")
    {
        Console.WriteLine("Sending flash...");
        var r = await client.FlashAsync(vin);
        Console.WriteLine($"invokeStatus: {r.InvokeStatus}{(string.IsNullOrEmpty(r.Message) ? "" : " – " + r.Message)}");
        return r.Succeeded ? 0 : 1;
    }

    if (cmd == "doors")
    {
        foreach (var (k, f) in await client.GetDoorsAsync(vin)) Console.WriteLine($"{k,-18} {f.Value} ({f.Timestamp?.ToLocalTime():yyyy-MM-dd HH:mm})");
        foreach (var (k, f) in await client.GetWindowsAsync(vin)) Console.WriteLine($"{k,-18} {f.Value} ({f.Timestamp?.ToLocalTime():yyyy-MM-dd HH:mm})");
        return 0;
    }

    var e = await client.GetEnergyStateAsync(vin);

    Console.WriteLine($"VIN:               {vin}");
    Console.WriteLine($"Battery (SoC):     {e.BatteryChargeLevel?.Display() ?? "n/a"}");
    Console.WriteLine($"Estimated range:   {e.Range?.Display() ?? "n/a"}");
    Console.WriteLine($"Charging status:   {e.ChargingStatus?.Display() ?? "n/a"}");
    Console.WriteLine($"Connection:        {e.Connection?.Display() ?? "n/a"}");
    Console.WriteLine($"Target level:      {e.TargetBatteryChargeLevel?.Display() ?? "n/a"}");
    Console.WriteLine($"Time to target:    {e.EstimatedChargingTime?.Display() ?? "n/a"}");
    Console.WriteLine($"Charging power:    {e.ChargingPower?.Display() ?? "n/a"}");
    if (e.BatteryChargeLevel?.Time is { } ts)
        Console.WriteLine($"Last updated:      {ts.ToLocalTime():yyyy-MM-dd HH:mm:ss}");
    async Task<Dictionary<string, CvField>?> TryGet(Func<Task<Dictionary<string, CvField>>> f)
    {
        try { return await f(); } catch (HttpRequestException) { return null; }
    }
    var doors = await TryGet(() => client.GetDoorsAsync(vin));
    var windows = await TryGet(() => client.GetWindowsAsync(vin));
    var s = CarStatus.From(doors, windows);
    Console.WriteLine($"Lock:              {s.Locked switch { true => "locked", false => "unlocked", _ => "n/a" }}");
    Console.WriteLine($"Open doors:        {(doors is null ? "n/a" : s.OpenDoors.Count == 0 ? "none" : string.Join(", ", s.OpenDoors))}");
    Console.WriteLine($"Open windows:      {(windows is null ? "n/a" : s.OpenWindows.Count == 0 ? "none" : string.Join(", ", s.OpenWindows))}");
    return 0;
}
catch (Exception ex)
{
    Console.Error.WriteLine("Error: " + ex.Message);
    return 1;
}
