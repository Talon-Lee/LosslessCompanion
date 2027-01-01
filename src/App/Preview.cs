using Avalonia.Headless;
using Avalonia.Media.Imaging;
using Avalonia.Threading;

namespace LosslessCompanion.UI;

/// <summary>Draws the app without a screen. Each argument is one step, so a run can go through many states:
/// those of <see cref="Steps"/> and state scale=2 needles=0.4,0.3 type=text hover=10,20 click=10,20 down=10,20 up=10,20 frames=name,8,40 slow=8 right=10,20 wait=500 shot=name.png</summary>
public static class Preview
{
    public static int Run(string[] args)
    {
        ArtworkStore.IsOffline = true;
        AppBuilder.Configure<App>().UseSkia().UseHeadless(new() { UseHeadlessDrawing = false }).With(new FontManagerOptions { DefaultFamilyName = "Inter" }).SetupWithoutStarting();
        App.Stream = _ => new PretendStream();
        App.Launch(a => Dispatcher.UIThread.Post(a), () => null);
        var m = App.Model;
        m.RefreshDevices();
        m.Library.Scan(m.Settings.LibraryFolders);
        Wait(m.BuildAsync());
        App.Window.Show();
        Settle(600);
        var folder = Environment.GetEnvironmentVariable("LC_SHOTS") ?? "/tmp/shots";
        Directory.CreateDirectory(folder);
        foreach (var arg in args)
        {
            var (name, value) = arg.Split('=', 2) is [var n, var v] ? (n, v) : (arg, "");
            var watch = System.Diagnostics.Stopwatch.StartNew();
            switch (name)
            {
                case "state": Console.WriteLine($"{m.Player.Status} {m.Player.Message} {m.Player.Queue.Count} {m.Player.Index} {m.Device?.Name} frames={Frames.Running}"); break;
                case "slow": Frames.Speed = 1 / double.Parse(value, System.Globalization.CultureInfo.InvariantCulture); break;
                case "scale": App.Window.SetRenderScaling(double.Parse(value)); break;
                case "needles": var l = value.Split(','); StereoMeter.Fixed = (double.Parse(l[0]), double.Parse(l[1])); App.Window.Update(); break;
                case "type": Type(App.Window, value); break;
                case "hover": var at = value.Split(','); App.Window.MouseMove(new(double.Parse(at[0]), double.Parse(at[1]))); break;
                case "click": var c = value.Split(','); App.Window.MouseDown(new(double.Parse(c[0]), double.Parse(c[1])), Avalonia.Input.MouseButton.Left); App.Window.MouseUp(new(double.Parse(c[0]), double.Parse(c[1])), Avalonia.Input.MouseButton.Left); break;
                case "right": var r = value.Split(','); App.Window.MouseDown(new(double.Parse(r[0]), double.Parse(r[1])), Avalonia.Input.MouseButton.Right); App.Window.MouseUp(new(double.Parse(r[0]), double.Parse(r[1])), Avalonia.Input.MouseButton.Right); break;
                case "wait": Settle(int.Parse(value)); break;
                case "shot":
                    Settle(500);
                    App.Window.CaptureRenderedFrame()?.Save(Path.Combine(folder, value), PngBitmapEncoderOptions.Default);
                    Console.WriteLine("shot " + value);
                    continue;
                // Pictures of a movement: frames=name,count,milliseconds between two.
                case "frames":
                    var f = value.Split(',');
                    for (var i = 0; i < int.Parse(f[1]); i++) { App.Window.CaptureRenderedFrame()?.Save(Path.Combine(folder, $"{f[0]}-{i:00}.png"), PngBitmapEncoderOptions.Default); Settle(int.Parse(f[2])); }
                    continue;
                case "down": var d = value.Split(','); App.Window.MouseDown(new(double.Parse(d[0]), double.Parse(d[1])), Avalonia.Input.MouseButton.Left); continue;
                case "up": var u = value.Split(','); App.Window.MouseUp(new(double.Parse(u[0]), double.Parse(u[1])), Avalonia.Input.MouseButton.Left); continue;
                default: if (!Steps.Do(name, value)) { Console.WriteLine("unknown step " + arg); return 1; } break;
            }
            Settle(60);
            if (watch.ElapsedMilliseconds > 400) Console.WriteLine($"{arg}: {watch.ElapsedMilliseconds} ms");
        }
        m.Dispose();
        return 0;
    }

    /// <summary>Apple Music that always does what it is asked.</summary>
    private sealed class PretendStream : IStreamTransport
    {
        private readonly System.Diagnostics.Stopwatch since = new();
        private double offset;
        private MusicEntry? entry;
        public StreamNowPlaying? Current => entry is not { } e ? null : new(e.Title, e.Artist, e.Album, e.Duration, offset + since.Elapsed.TotalSeconds, since.IsRunning, false);
        public event Action? Changed;
        private Task Set(Action a) { a(); Changed?.Invoke(); return Task.CompletedTask; }
        public bool Continues(QueueItem from, QueueItem to) => false;
        public Task PlayAsync(QueueItem i, QueueItem? from, SongChange change, CancellationToken cancel) => Set(() => { entry = i.Stream; offset = 0; since.Restart(); });
        public Task PrepareAsync(QueueItem item, CancellationToken cancel) => Task.CompletedTask;
        public double StartLead => 0;
        public bool PlaysOut => false;
        public Task PauseAsync() => Set(since.Stop);
        public Task WithdrawAsync() => PauseAsync();
        public Task ResumeAsync() => Set(since.Start);
        public bool HoldsDevice => Current is { IsPlaying: true };
        public Task ReleaseAsync(bool atEnd) => PauseAsync();
        public Task AnnounceAsync() => Task.CompletedTask;
        public Task SeekAsync(double seconds) => Set(() => { offset = seconds - since.Elapsed.TotalSeconds; });
        public Task NextAsync() => Task.CompletedTask;
        public Task PreviousAsync() => Task.CompletedTask;
    }

    private static void Type(Window w, string text) { App.Window.ShowsSidebar = true; w.KeyPressQwerty(Avalonia.Input.PhysicalKey.F, Avalonia.Input.RawInputModifiers.Control); Settle(30); w.KeyTextInput(text); }

    private static void Settle(int ms)
    {
        for (var end = Environment.TickCount64 + ms; Environment.TickCount64 < end;)
        {
            Dispatcher.UIThread.RunJobs();
            AvaloniaHeadlessPlatform.ForceRenderTimerTick();
            Thread.Sleep(8);
        }
        Dispatcher.UIThread.RunJobs();
    }

    private static void Wait(Task t) { while (!t.IsCompleted) { Dispatcher.UIThread.RunJobs(); Thread.Sleep(5); } t.GetAwaiter().GetResult(); }
}
