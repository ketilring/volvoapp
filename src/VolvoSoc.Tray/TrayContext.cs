using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace VolvoSoc.Tray;

public sealed class TrayContext : ApplicationContext
{
    static readonly TimeSpan ClickRefreshAge = TimeSpan.FromMinutes(5);

    readonly TraySettings _settings = TraySettings.Load();
    readonly HttpClient _http = new() { Timeout = TimeSpan.FromSeconds(90) };
    readonly ProxyClient _client;
    readonly NotifyIcon _icon;
    readonly SocPopup _popup = new();
    readonly System.Windows.Forms.Timer _timer = new();
    readonly ToolStripMenuItem _autostart;
    readonly SynchronizationContext _ui;

    SocResponse? _data;
    string? _error;
    DateTimeOffset? _fetchedAt;
    bool _busy;
    IntPtr _hIcon;

    public TrayContext()
    {
        _client = new ProxyClient(_http);
        _autostart = new ToolStripMenuItem("Start med Windows", null, (_, _) => ToggleAutostart()) { Checked = Autostart.IsEnabled };
        var menu = new ContextMenuStrip();
        menu.Items.Add("Oppdater", null, (_, _) => Fire(RefreshAsync, "menu refresh"));
        menu.Items.Add("Innstillinger …", null, (_, _) => OpenSettings());
        menu.Items.Add(_autostart);
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("Avslutt", null, (_, _) => { Log.Info("Exit chosen in menu"); ExitThread(); });

        _icon = new NotifyIcon { ContextMenuStrip = menu, Visible = true, Text = "Volvo-batteri" };
        _icon.MouseClick += (_, e) => { if (e.Button == MouseButtons.Left) Fire(OnLeftClickAsync, "click"); };
        _popup.CreateControl(); // create the handle on the UI thread
        _ui = SynchronizationContext.Current ?? new WindowsFormsSynchronizationContext();
        RenderIcon();

        _timer.Tick += (_, _) => Fire(RefreshAsync, "timer");
        SystemEvents.SessionSwitch += OnSessionSwitch;
        SystemEvents.PowerModeChanged += OnPowerModeChanged;
        SystemEvents.SessionEnding += OnSessionEnding;
        NetworkChange.NetworkAvailabilityChanged += OnNetworkAvailabilityChanged;

        if (!_settings.IsComplete) OpenSettings();
        StartTimer();
        Fire(RefreshAsync, "startup");
    }

    /// <summary>Runs an async UI action from an event handler; exceptions are logged instead of ending the app.</summary>
    static async void Fire(Func<Task> action, string what)
    {
        try { await action(); }
        catch (Exception ex) { Log.Error($"Unhandled error in {what}", ex); }
    }

    void StartTimer()
    {
        _timer.Interval = (int)TimeSpan.FromMinutes(Math.Max(5, _settings.IntervalMinutes)).TotalMilliseconds;
        _timer.Start();
    }

    async Task OnLeftClickAsync()
    {
        UpdatePopup();
        _popup.ShowNearTray();
        if (_fetchedAt is null || DateTimeOffset.Now - _fetchedAt > ClickRefreshAge || _error is not null)
            await RefreshAsync();
    }

    async Task RefreshAsync()
    {
        if (_busy || !_settings.IsComplete) { if (!_settings.IsComplete) SetError("Ikke konfigurert – høyreklikk → Innstillinger"); return; }
        _busy = true;
        UpdatePopup();
        try
        {
            _data = await _client.GetSocAsync(_settings.ProxyUrl, _settings.ApiKey);
            _fetchedAt = DateTimeOffset.Now;
            _error = null;
        }
        catch (Exception ex)
        {
            // Any failure (network loss in standby, timeouts, unexpected types) is shown as an error, never thrown.
            _error = ProxyException.Describe(ex);
            Log.Info($"Refresh failed: {ex.GetType().Name}: {_error}");
        }
        finally
        {
            _busy = false;
            RenderIcon();
            UpdatePopup();
        }
    }

    void SetError(string message)
    {
        _error = message;
        RenderIcon();
        UpdatePopup();
    }

    void UpdatePopup()
    {
        if (!_popup.IsDisposed) _popup.SetData(_data, _error, _busy, _fetchedAt);
    }

    void RenderIcon()
    {
        try { RenderIconCore(); }
        catch (Exception ex) { Log.Error("Rendering the tray icon failed", ex); } // e.g. GDI unavailable during a display reset at wake
    }

    void RenderIconCore()
    {
        int size = SystemInformation.SmallIconSize.Width;
        using var bmp = new Bitmap(size, size);
        using (var g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
            g.Clear(Color.Transparent);
            var soc = _data?.Soc;
            var color = _error is not null && _data is null ? Color.Gray : SocPopup.LevelColor(soc);
            using (var path = RoundedRect(new RectangleF(0, 0, size - 1, size - 1), size / 5f))
            using (var brush = new SolidBrush(color))
                g.FillPath(brush, path);

            string text = soc is int v ? v.ToString() : "?";
            float scale = text.Length switch { 1 => 0.7f, 2 => 0.56f, _ => 0.4f };
            using var font = new Font("Segoe UI", size * scale, FontStyle.Bold, GraphicsUnit.Pixel);
            using var sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center };
            g.DrawString(text, font, Brushes.White, new RectangleF(0, 1, size, size), sf);
            if (_data?.Charging?.Equals("CHARGING", StringComparison.OrdinalIgnoreCase) == true)
            {
                using var bolt = new SolidBrush(Color.Yellow);
                g.FillEllipse(bolt, size - size / 3f, 0, size / 3f, size / 3f);
            }
        }

        var old = _hIcon;
        _hIcon = bmp.GetHicon();
        _icon.Icon = Icon.FromHandle(_hIcon);
        if (old != IntPtr.Zero) DestroyIcon(old);
        _icon.Text = Tooltip();
    }

    string Tooltip()
    {
        string text = _data is null
            ? "Volvo-batteri – " + (_error ?? "henter …")
            : $"XC40: {_data.Soc} % · {_data.RangeKm} km · {_data.ChargingText}" + (_error is not null ? " (oppdatering feilet)" : "");
        return text.Length > 127 ? text[..127] : text;
    }

    static GraphicsPath RoundedRect(RectangleF r, float radius)
    {
        var p = new GraphicsPath();
        float d = radius * 2;
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    void OpenSettings()
    {
        _popup.Hide();
        using var form = new SettingsForm(_settings);
        if (form.ShowDialog() == DialogResult.OK)
        {
            StartTimer();
            Fire(RefreshAsync, "settings");
        }
    }

    void ToggleAutostart()
    {
        Autostart.Set(!Autostart.IsEnabled);
        _autostart.Checked = Autostart.IsEnabled;
    }

    void OnSessionSwitch(object? sender, SessionSwitchEventArgs e)
    {
        if (e.Reason == SessionSwitchReason.SessionLock) _timer.Stop();
        else if (e.Reason == SessionSwitchReason.SessionUnlock) { StartTimer(); Fire(RefreshIfOldAsync, "unlock"); }
    }

    void OnPowerModeChanged(object? sender, PowerModeChangedEventArgs e)
    {
        if (e.Mode == PowerModes.Suspend) { Log.Info("Suspend"); _timer.Stop(); }
        else if (e.Mode == PowerModes.Resume)
        {
            Log.Info("Resume");
            StartTimer();
            // The network is often still down right after wake; the network-available event retries as well.
            Fire(async () => { await Task.Delay(TimeSpan.FromSeconds(15)); await RefreshIfOldAsync(); }, "resume");
        }
    }

    void OnNetworkAvailabilityChanged(object? sender, NetworkAvailabilityEventArgs e)
    {
        // Raised on a thread-pool thread: marshal to the UI thread.
        Log.Info($"Network available: {e.IsAvailable}");
        if (e.IsAvailable) _ui.Post(_ => Fire(RefreshIfOldAsync, "network"), null);
    }

    void OnSessionEnding(object? sender, SessionEndingEventArgs e) => Log.Info($"Session ending: {e.Reason}");

    Task RefreshIfOldAsync() =>
        _error is not null || _fetchedAt is null || DateTimeOffset.Now - _fetchedAt > TimeSpan.FromMinutes(_settings.IntervalMinutes)
            ? RefreshAsync() : Task.CompletedTask;

    protected override void ExitThreadCore()
    {
        Log.Info("Exiting");
        SystemEvents.SessionSwitch -= OnSessionSwitch;
        SystemEvents.PowerModeChanged -= OnPowerModeChanged;
        SystemEvents.SessionEnding -= OnSessionEnding;
        NetworkChange.NetworkAvailabilityChanged -= OnNetworkAvailabilityChanged;
        _popup.AllowClose = true;
        _timer.Dispose();
        _icon.Visible = false;
        _icon.Dispose();
        _popup.Dispose();
        _http.Dispose();
        if (_hIcon != IntPtr.Zero) DestroyIcon(_hIcon);
        base.ExitThreadCore();
    }

    [DllImport("user32.dll")]
    static extern bool DestroyIcon(IntPtr handle);
}
