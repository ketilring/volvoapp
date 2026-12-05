namespace VolvoSoc.Tray;

static class Program
{
    [STAThread]
    static void Main()
    {
        using var mutex = new Mutex(true, @"Local\VolvoSocTray", out bool first);
        if (!first) return;
        var nb = System.Globalization.CultureInfo.GetCultureInfo("nb-NO");
        System.Globalization.CultureInfo.DefaultThreadCurrentCulture = nb;
        System.Globalization.CultureInfo.DefaultThreadCurrentUICulture = nb;
        Thread.CurrentThread.CurrentCulture = Thread.CurrentThread.CurrentUICulture = nb;
        ApplicationConfiguration.Initialize();
        Application.Run(new TrayContext());
    }
}
