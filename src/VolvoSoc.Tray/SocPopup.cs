using System.Drawing.Drawing2D;
using System.Drawing.Text;

namespace VolvoSoc.Tray;

/// <summary>Small borderless popup shown above the notification area.</summary>
public sealed class SocPopup : Form
{
    SocResponse? _data;
    string? _error;
    bool _busy;
    DateTimeOffset? _fetchedAt;

    public SocPopup()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        BackColor = Color.FromArgb(32, 32, 36);
        DoubleBuffered = true;
        KeyPreview = true;
        KeyDown += (_, e) => { if (e.KeyCode == Keys.Escape) Hide(); };
        Deactivate += (_, _) => Hide();
        Click += (_, _) => Hide();
    }

    public bool AllowClose;

    /// <summary>Hide instead of closing (Alt+F4 / WM_CLOSE) so the popup is never disposed while the app runs.</summary>
    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (!AllowClose && e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; Hide(); return; }
        Log.Info($"Popup closing: {e.CloseReason}");
        base.OnFormClosing(e);
    }

    float S => DeviceDpi / 96f;

    public void SetData(SocResponse? data, string? error, bool busy, DateTimeOffset? fetchedAt)
    {
        (_data, _error, _busy, _fetchedAt) = (data, error, busy, fetchedAt);
        Invalidate();
    }

    public void ShowNearTray()
    {
        Size = new Size((int)(280 * S), (int)(150 * S));
        var cursor = Cursor.Position;
        var wa = Screen.FromPoint(cursor).WorkingArea;
        int margin = (int)(8 * S);
        int x = Math.Clamp(cursor.X - Width / 2, wa.Left + margin, wa.Right - Width - margin);
        int y = cursor.Y > wa.Top + wa.Height / 2 ? wa.Bottom - Height - margin : wa.Top + margin;
        Location = new Point(x, y);
        Show();
        Activate();
    }

    public static Color LevelColor(int? soc) => soc switch
    {
        null => Color.Gray,
        < 20 => Color.FromArgb(220, 60, 60),
        < 50 => Color.FromArgb(230, 170, 30),
        _ => Color.FromArgb(60, 180, 90),
    };

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;
        float s = S, pad = 14 * s;
        using var border = new Pen(Color.FromArgb(70, 70, 78));
        g.DrawRectangle(border, 0, 0, Width - 1, Height - 1);

        using var title = new Font("Segoe UI", 9f);
        using var big = new Font("Segoe UI Semibold", 26f);
        using var mid = new Font("Segoe UI", 10.5f);
        using var small = new Font("Segoe UI", 8.5f);
        using var white = new SolidBrush(Color.White);
        using var grey = new SolidBrush(Color.FromArgb(170, 170, 178));

        g.DrawString("Volvo XC40 Recharge", title, grey, pad, pad * 0.7f);

        var soc = _data?.Soc;
        string socText = soc is null ? "–" : $"{soc} %";
        g.DrawString(socText, big, white, pad - 4 * s, 26 * s);

        // Status lines to the right of the big number.
        float tx = 130 * s, ty = 32 * s;
        g.DrawString(_data?.ChargingText ?? (_busy ? "Henter …" : "Ingen data"), mid, white, tx, ty);
        if (_data is not null)
        {
            g.DrawString(_data.ConnectedText, small, grey, tx, ty + 22 * s);
            var extra = string.Join(" · ", new[] { _data.RangeKm is int r ? $"{r} km" : null, _data.Target is int t ? $"mål {t} %" : null }.OfType<string>());
            g.DrawString(extra, small, grey, tx, ty + 38 * s);
        }

        // Charge bar.
        var bar = new RectangleF(pad, 96 * s, Width - 2 * pad, 10 * s);
        using (var bg = new SolidBrush(Color.FromArgb(60, 60, 66))) g.FillRectangle(bg, bar);
        if (soc is int v)
        {
            using var fill = new SolidBrush(LevelColor(v));
            g.FillRectangle(fill, bar with { Width = bar.Width * Math.Clamp(v, 0, 100) / 100f });
            if (_data?.Target is int tgt)
            {
                using var tp = new Pen(Color.White, 1.5f * s);
                float mx = bar.X + bar.Width * Math.Clamp(tgt, 0, 100) / 100f;
                g.DrawLine(tp, mx, bar.Y - 3 * s, mx, bar.Bottom + 3 * s);
            }
        }

        string footer = _busy ? "Oppdaterer …"
            : _error is not null ? $"⚠ {_error}"
            : _data?.UpdatedAt is DateTimeOffset u ? $"Bilen oppdatert {When(u)}" + (_data.Stale ? " (utdatert)" : "")
            : "";
        if (!_busy && _error is null && _fetchedAt is DateTimeOffset f) footer += $" · hentet {When(f)}";
        using var footBrush = new SolidBrush(_error is not null && !_busy ? Color.FromArgb(240, 150, 120) : Color.FromArgb(170, 170, 178));
        g.DrawString(footer, small, footBrush, new RectangleF(pad, 116 * s, Width - 2 * pad, 30 * s));
    }

    static string When(DateTimeOffset t)
    {
        var local = t.ToLocalTime();
        return local.Date == DateTime.Today ? $"kl. {local:HH:mm}" : $"{local:d. MMM} kl. {local:HH:mm}";
    }
}
