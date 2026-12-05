using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Win32;

namespace VolvoSoc.Tray;

/// <summary>Stored in %APPDATA%\VolvoApp\tray.json; the API key is DPAPI-encrypted for the current user.</summary>
public sealed class TraySettings
{
    public string ProxyUrl { get; set; } = "";
    public string EncryptedApiKey { get; set; } = "";
    public int IntervalMinutes { get; set; } = 15;

    static readonly string FilePath = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "VolvoApp", "tray.json");
    static readonly byte[] Entropy = Encoding.UTF8.GetBytes("VolvoSoc.Tray");

    public bool IsComplete => Uri.TryCreate(ProxyUrl, UriKind.Absolute, out _) && EncryptedApiKey.Length > 0;

    public string ApiKey
    {
        get
        {
            if (EncryptedApiKey.Length == 0) return "";
            try
            {
                var bytes = ProtectedData.Unprotect(Convert.FromBase64String(EncryptedApiKey), Entropy, DataProtectionScope.CurrentUser);
                return Encoding.UTF8.GetString(bytes);
            }
            catch (CryptographicException) { return ""; }
            catch (FormatException) { return ""; }
        }
        set => EncryptedApiKey = string.IsNullOrEmpty(value) ? "" : Convert.ToBase64String(
            ProtectedData.Protect(Encoding.UTF8.GetBytes(value), Entropy, DataProtectionScope.CurrentUser));
    }

    public static TraySettings Load()
    {
        try
        {
            if (File.Exists(FilePath))
                return JsonSerializer.Deserialize<TraySettings>(File.ReadAllText(FilePath)) ?? new();
        }
        catch (JsonException) { }
        return new();
    }

    public void Save()
    {
        Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
        File.WriteAllText(FilePath, JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true }));
    }
}

public static class Autostart
{
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const string Name = "VolvoSocTray";

    public static bool IsEnabled
    {
        get
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunKey);
            return key?.GetValue(Name) is string s && s.Contains(Environment.ProcessPath!, StringComparison.OrdinalIgnoreCase);
        }
    }

    public static void Set(bool enabled)
    {
        using var key = Registry.CurrentUser.CreateSubKey(RunKey);
        if (enabled) key.SetValue(Name, $"\"{Environment.ProcessPath}\"");
        else key.DeleteValue(Name, throwOnMissingValue: false);
    }
}
