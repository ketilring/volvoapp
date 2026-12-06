namespace VolvoSoc.Tray;

static class Program
{
    [STAThread]
    static void Main()
    {
        using var mutex = new Mutex(true, @"Local\VolvoSocTray", out bool first);
        if (!first) { Log.Info("Another instance is already running; exiting"); return; }
        var nb = System.Globalization.CultureInfo.GetCultureInfo("nb-NO");
        System.Globalization.CultureInfo.DefaultThreadCurrentCulture = nb;
        System.Globalization.CultureInfo.DefaultThreadCurrentUICulture = nb;
        Thread.CurrentThread.CurrentCulture = Thread.CurrentThread.CurrentUICulture = nb;

        // Never show the WinForms "unhandled exception" dialog (its Quit button silently ends the app); log and keep running.
        Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
        Application.ThreadException += (_, e) => Log.Error("Unhandled UI exception (continuing)", e.Exception);
        AppDomain.CurrentDomain.UnhandledException += (_, e) =>
            Log.Error($"Unhandled exception (terminating={e.IsTerminating})", e.ExceptionObject as Exception);
        TaskScheduler.UnobservedTaskException += (_, e) => { Log.Error("Unobserved task exception", e.Exception); e.SetObserved(); };
        AppDomain.CurrentDomain.ProcessExit += (_, _) => Log.Info("Process exit");

        // Let Windows restart the app after a crash/hang or an update restart (after it has run for 60 s).
        RegisterApplicationRestart(null, 0);

        Log.Info($"Started {Environment.ProcessPath} v{typeof(Program).Assembly.GetName().Version}");
        ApplicationConfiguration.Initialize();
        Application.Run(new TrayContext());
        Log.Info("Message loop ended");
    }

    [System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    static extern int RegisterApplicationRestart(string? commandLine, int flags);
}
