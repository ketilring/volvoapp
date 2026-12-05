namespace VolvoSoc.Tray;

public sealed class SettingsForm : Form
{
    readonly TextBox _url = new() { Width = 360 };
    readonly TextBox _key = new() { Width = 360, UseSystemPasswordChar = true };
    readonly NumericUpDown _interval = new() { Minimum = 5, Maximum = 240, Width = 80 };
    readonly Label _status = new() { AutoSize = true, ForeColor = SystemColors.GrayText };
    readonly TraySettings _settings;

    public SettingsForm(TraySettings settings)
    {
        _settings = settings;
        Text = "Volvo-batteri – Innstillinger";
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = MinimizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        AutoScaleMode = AutoScaleMode.Dpi;
        AutoSize = true;
        AutoSizeMode = AutoSizeMode.GrowAndShrink;
        Padding = new Padding(12);

        _url.Text = settings.ProxyUrl;
        _url.PlaceholderText = "https://volvosoc-proxy.<id>.northeurope.azurecontainerapps.io";
        _key.Text = settings.ApiKey;
        _interval.Value = Math.Clamp(settings.IntervalMinutes, 5, 240);

        var test = new Button { Text = "Test", AutoSize = true };
        var ok = new Button { Text = "Lagre", AutoSize = true, DialogResult = DialogResult.OK };
        var cancel = new Button { Text = "Avbryt", AutoSize = true, DialogResult = DialogResult.Cancel };
        test.Click += async (_, _) => await TestAsync(test);
        ok.Click += (_, e) => Save();
        AcceptButton = ok;
        CancelButton = cancel;

        var grid = new TableLayoutPanel { ColumnCount = 2, AutoSize = true, Dock = DockStyle.Fill };
        grid.Controls.Add(new Label { Text = "Proxy-URL", AutoSize = true, Anchor = AnchorStyles.Left }, 0, 0);
        grid.Controls.Add(_url, 1, 0);
        grid.Controls.Add(new Label { Text = "API-nøkkel", AutoSize = true, Anchor = AnchorStyles.Left }, 0, 1);
        grid.Controls.Add(_key, 1, 1);
        grid.Controls.Add(new Label { Text = "Oppdatering (min)", AutoSize = true, Anchor = AnchorStyles.Left }, 0, 2);
        grid.Controls.Add(_interval, 1, 2);
        grid.Controls.Add(_status, 1, 3);
        var buttons = new FlowLayoutPanel { FlowDirection = FlowDirection.RightToLeft, AutoSize = true, Dock = DockStyle.Fill };
        buttons.Controls.AddRange([cancel, ok, test]);
        grid.Controls.Add(buttons, 1, 4);
        Controls.Add(grid);
    }

    async Task TestAsync(Button button)
    {
        button.Enabled = false;
        _status.Text = "Tester … (første kall etter hvile kan ta opptil ett minutt)";
        try
        {
            using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(90) };
            var soc = await new ProxyClient(http).GetSocAsync(_url.Text.Trim(), _key.Text.Trim());
            _status.Text = $"OK: {soc.Soc} % · {soc.ChargingText}";
        }
        catch (Exception ex) when (ex is ProxyException or HttpRequestException or TaskCanceledException or System.Text.Json.JsonException or UriFormatException or InvalidOperationException)
        {
            _status.Text = "Feilet: " + ProxyException.Describe(ex);
        }
        finally { button.Enabled = true; }
    }

    void Save()
    {
        _settings.ProxyUrl = _url.Text.Trim().TrimEnd('/');
        _settings.ApiKey = _key.Text.Trim();
        _settings.IntervalMinutes = (int)_interval.Value;
        _settings.Save();
    }
}
