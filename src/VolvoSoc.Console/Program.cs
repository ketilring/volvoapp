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
    Console.WriteLine("Usage: VolvoSoc.Console [status|login|logout|check]\n  (default) status: print battery state; logs in automatically if needed\n  check: probe the authorize URL without logging in");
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
    using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(30) };
    var auth = new VolvoAuth(settings, http);

    if (cmd == "check")
    {
        Console.WriteLine(await auth.CheckAuthorizeUrlAsync());
        return 0;
    }

    if (cmd == "login")
    {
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
    return 0;
}
catch (Exception ex)
{
    Console.Error.WriteLine("Error: " + ex.Message);
    return 1;
}
