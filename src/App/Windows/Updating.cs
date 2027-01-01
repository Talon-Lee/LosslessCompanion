using System.Diagnostics;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Threading;

namespace LosslessCompanion.UI;

/// <summary>When to look for a new version and when to hand over to its setup. The rules are <see cref="UpdateRules"/>.</summary>
public static class Updating
{
    private static DispatcherTimer? timer;
    private static double? awaySince;
    private static bool called, launched, onQuit;

    /// <summary>Only the installed copy updates itself: the setup always installs there, whatever was running.</summary>
    private static bool IsInstalled => string.Equals(Path.GetDirectoryName(Environment.ProcessPath),
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Lossless Companion"), StringComparison.OrdinalIgnoreCase);

    public static bool IsInstalling
    {
        get
        {
            if (!Mutex.TryOpenExisting(@"Local\LosslessCompanion.Updating", out var running)) return false;
            running.Dispose();
            return true;
        }
    }

    public static void Begin(IClassicDesktopStyleApplicationLifetime desktop)
    {
        App.Install = () => { if (UpdateRules.Installs(InstallMoment.Pressed, App.InstallFacts()) && Launch("show")) Platform.Quit(); };
        // Windows shutting down is not the user quitting; a setup started then would be cut off.
        desktop.ShutdownRequested += (_, _) => called = true;
        // Looked at while the player and Apple Music can still be asked; the setup starts after everything has been saved.
        App.Window.Closed += (_, _) => onQuit = UpdateRules.Installs(called ? InstallMoment.Called : InstallMoment.Quit, App.InstallFacts());
        var ticks = 0;
        timer = new() { Interval = TimeSpan.FromSeconds(5) };
        timer.Tick += (_, _) =>
        {
            // The first look half a minute after the start, which has enough to do.
            if (++ticks >= 6 && !App.Model.Settings.NoAutoUpdate && IsInstalled && App.Updates.IsDue) _ = Task.Run(App.Updates.CheckAsync);
            var w = App.Window;
            var away = (!w.IsVisible || w.WindowState == WindowState.Minimized || !w.IsActive)
                && App.Model.Player.Status == PlaybackStatus.Idle && !App.AppleMusicPlays && !w.Sheets.IsOpen;
            awaySince = away ? awaySince ?? App.Now : null;
            if (awaySince is { } since && UpdateRules.Installs(InstallMoment.Away, App.InstallFacts(w.Sheets.IsOpen, App.Now - since)) && Launch("tray")) Platform.Quit();
        };
        timer.Start();
    }

    /// <summary>--quit, from the setup, the uninstaller or by hand, never installs anything.</summary>
    public static void Called() => called = true;

    public static void AfterRun() { if (onQuit) Launch("no"); }

    private static bool Launch(string again)
    {
        var u = App.Updates;
        if (launched || !IsInstalled || IsInstalling || u.Ready is not { } release) return false;
        using var verified = u.OpenVerified();
        if (verified == null) return false;
        u.Attempted();
        try
        {
            // Not from the program folder, which the setup has to remove.
            var setup = new ProcessStartInfo(verified.Name, $"/S /UPDATE={again}") { UseShellExecute = false, WorkingDirectory = AppPaths.Updates };
            using var process = Process.Start(setup);
            Log.Write($"Update: installing {release.Version} ({again})");
            return launched = true;
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or IOException or InvalidOperationException)
        {
            Log.Write($"Update: the setup did not start: {e.Message}");
            return false;
        }
    }
}
