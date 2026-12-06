using System.Text.Json;
using System.Text.Json.Serialization;

namespace VolvoSoc;

public sealed class VolvoSettings
{
    public string ClientId { get; set; } = "";
    public string ClientSecret { get; set; } = "";
    public string VccApiKey { get; set; } = "";
    public string RedirectUri { get; set; } = "https://oauth.pstmn.io/v1/callback";
    public const string DefaultScopes = "openid energy:state:read conve:climatization_start_stop conve:doors_status conve:windows_status conve:honk_flash conve:lock_status location:read";
    public string Scopes { get; set; } = DefaultScopes;
    public string? Vin { get; set; }
    /// <summary>Path to tokens.json; defaults to %LOCALAPPDATA%\VolvoApp\tokens.json.</summary>
    public string? TokenPath { get; set; }

    public string ResolvedTokenPath => string.IsNullOrWhiteSpace(TokenPath)
        ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "VolvoApp", "tokens.json")
        : TokenPath;

    public void Validate()
    {
        var missing = new List<string>();
        if (string.IsNullOrWhiteSpace(ClientId)) missing.Add("Volvo:ClientId");
        if (string.IsNullOrWhiteSpace(ClientSecret)) missing.Add("Volvo:ClientSecret");
        if (string.IsNullOrWhiteSpace(VccApiKey)) missing.Add("Volvo:VccApiKey");
        if (missing.Count > 0)
            throw new InvalidOperationException(
                "Missing settings: " + string.Join(", ", missing) +
                ". Set with: dotnet user-secrets set \"Volvo:ClientId\" \"...\" (see README).");
    }
}

public sealed class TokenSet
{
    [JsonPropertyName("access_token")] public string AccessToken { get; set; } = "";
    [JsonPropertyName("refresh_token")] public string? RefreshToken { get; set; }
    [JsonPropertyName("expires_in")] public int ExpiresIn { get; set; }
    public DateTimeOffset ExpiresAt { get; set; }
}

public sealed class VehicleList
{
    [JsonPropertyName("data")] public List<VehicleRef> Data { get; set; } = new();
}

public sealed class VehicleDetailsResponse
{
    [JsonPropertyName("data")] public VehicleDetails? Data { get; set; }
}

public sealed class VehicleDetails
{
    [JsonPropertyName("vin")] public string? Vin { get; set; }
    [JsonPropertyName("modelYear")] public int? ModelYear { get; set; }
    [JsonPropertyName("batteryCapacityKWH")] public double? BatteryCapacityKwh { get; set; }
    [JsonPropertyName("descriptions")] public VehicleDescriptions? Descriptions { get; set; }
}

public sealed class VehicleDescriptions
{
    [JsonPropertyName("model")] public string? Model { get; set; }
}

public sealed class VehicleRef
{
    [JsonPropertyName("vin")] public string Vin { get; set; } = "";
}

public sealed class CommandResponse
{
    [JsonPropertyName("data")] public CommandResult? Data { get; set; }
}

public sealed class CommandResult
{
    [JsonPropertyName("vin")] public string? Vin { get; set; }
    [JsonPropertyName("invokeStatus")] public string InvokeStatus { get; set; } = "UNKNOWN";
    [JsonPropertyName("message")] public string? Message { get; set; }

    public bool Succeeded => InvokeStatus is "COMPLETED" or "DELIVERED" or "SUCCESS" or "RUNNING";
}

public sealed class LocationResponse
{
    [JsonPropertyName("data")] public LocationData? Data { get; set; }
}

public sealed class LocationData
{
    [JsonPropertyName("geometry")] public LocationGeometry? Geometry { get; set; }
}

public sealed class LocationGeometry
{
    [JsonPropertyName("coordinates")] public double[]? Coordinates { get; set; }
}

public sealed class CvData
{
    [JsonPropertyName("data")] public Dictionary<string, CvField>? Data { get; set; }
}

/// <summary>A Connected Vehicle v2 status value, e.g. { "value": "OPEN", "timestamp": "..." }.</summary>
public sealed class CvField
{
    [JsonPropertyName("value")] public string? Value { get; set; }
    [JsonPropertyName("timestamp")] public DateTimeOffset? Timestamp { get; set; }

    public bool IsOpen => Value is "OPEN" or "AJAR";
}

/// <summary>Lock, doors and windows summarised for display.</summary>
public sealed class CarStatus
{
    static readonly string[] DoorKeys = ["frontLeftDoor", "frontRightDoor", "rearLeftDoor", "rearRightDoor", "tailGate", "hood", "tankLid"];
    static readonly string[] WindowKeys = ["frontLeftWindow", "frontRightWindow", "rearLeftWindow", "rearRightWindow", "sunroof"];

    /// <summary>true = LOCKED, false = UNLOCKED, null = unknown or not permitted.</summary>
    public bool? Locked { get; init; }
    public List<string> OpenDoors { get; init; } = new();
    public List<string> OpenWindows { get; init; } = new();
    public DateTimeOffset? UpdatedAt { get; init; }

    public static CarStatus From(Dictionary<string, CvField>? doors, Dictionary<string, CvField>? windows)
    {
        doors ??= new();
        windows ??= new();
        bool? locked = doors.TryGetValue("centralLock", out var l)
            ? l.Value switch { "LOCKED" => true, "UNLOCKED" => false, _ => null }
            : null;
        var times = doors.Values.Concat(windows.Values).Select(f => f.Timestamp).Where(t => t is not null);
        return new CarStatus
        {
            Locked = locked,
            OpenDoors = DoorKeys.Where(k => doors.TryGetValue(k, out var f) && f.IsOpen).ToList(),
            OpenWindows = WindowKeys.Where(k => windows.TryGetValue(k, out var f) && f.IsOpen).ToList(),
            UpdatedAt = times.Max(),
        };
    }
}

public sealed class EnergyState
{
    [JsonPropertyName("batteryChargeLevel")] public Field? BatteryChargeLevel { get; set; }
    [JsonPropertyName("electricRange")] public Field? ElectricRange { get; set; }
    [JsonPropertyName("estimatedDistanceToEmptyBattery")] public Field? EstimatedDistanceToEmptyBattery { get; set; }
    [JsonPropertyName("chargingStatus")] public Field? ChargingStatus { get; set; }
    [JsonPropertyName("chargerConnectionStatus")] public Field? ChargerConnectionStatus { get; set; }
    [JsonPropertyName("chargingConnectionStatus")] public Field? ChargingConnectionStatus { get; set; }
    [JsonPropertyName("targetBatteryChargeLevel")] public Field? TargetBatteryChargeLevel { get; set; }
    [JsonPropertyName("estimatedChargingTimeToTargetBatteryChargeLevel")] public Field? EstimatedChargingTime { get; set; }
    [JsonPropertyName("chargingPower")] public Field? ChargingPower { get; set; }
    [JsonPropertyName("chargingType")] public Field? ChargingType { get; set; }
    [JsonPropertyName("chargerPowerStatus")] public Field? ChargerPowerStatus { get; set; }
    [JsonPropertyName("chargingCurrentLimit")] public Field? ChargingCurrentLimit { get; set; }

    public Field? Range => ElectricRange ?? EstimatedDistanceToEmptyBattery;
    public Field? Connection => ChargerConnectionStatus ?? ChargingConnectionStatus;
}

public sealed class Field
{
    [JsonPropertyName("status")] public string? Status { get; set; }
    [JsonPropertyName("value")] public JsonElement Value { get; set; }
    [JsonPropertyName("unit")] public string? Unit { get; set; }
    [JsonPropertyName("code")] public string? Code { get; set; }
    [JsonPropertyName("updatedAt")] public DateTimeOffset? UpdatedAt { get; set; }
    [JsonPropertyName("timestamp")] public DateTimeOffset? Timestamp { get; set; }

    public DateTimeOffset? Time => UpdatedAt ?? Timestamp;

    bool Ok => Status is null || Status.Equals("OK", StringComparison.OrdinalIgnoreCase);
    public double? Number => Ok && Value.ValueKind == JsonValueKind.Number ? Value.GetDouble() : null;
    public string? Text => Ok && Value.ValueKind == JsonValueKind.String ? Value.GetString() : null;

    public string Display()
    {
        if (Status is not null && !Status.Equals("OK", StringComparison.OrdinalIgnoreCase))
            return $"n/a ({Code ?? Status})";
        if (Value.ValueKind == JsonValueKind.Undefined || Value.ValueKind == JsonValueKind.Null) return "n/a";
        var v = Value.ValueKind == JsonValueKind.Number ? Value.GetDouble().ToString("0.#", System.Globalization.CultureInfo.InvariantCulture) : Value.ToString();
        var unit = Unit switch { "percentage" => "%", null or "" => "", _ => " " + Unit };
        return v + unit;
    }
}
