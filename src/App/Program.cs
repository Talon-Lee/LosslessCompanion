using Avalonia;

namespace LosslessCompanion.UI;

public static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
#if !WINDOWS
        return Preview.Run(args);
#else
        return Platform.Start(args, () => Build().StartWithClassicDesktopLifetime(args, ShutdownMode.OnMainWindowClose));
#endif
    }

    /// <summary>LC_SOFTWARE draws without the graphics card, for a driver that shows nothing.</summary>
    public static AppBuilder Build()
    {
        var app = AppBuilder.Configure<App>().UsePlatformDetect().With(new FontManagerOptions { DefaultFamilyName = "Segoe UI Variable Text" });
        return Environment.GetEnvironmentVariable("LC_SOFTWARE") is null ? app : app.With(new Win32PlatformOptions { RenderingMode = [Win32RenderingMode.Software] });
    }
}
