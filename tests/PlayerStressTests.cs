using System.Collections.Concurrent;
using System.Runtime.ExceptionServices;
using Xunit.Abstractions;

namespace LosslessCompanion.Tests;

/// <summary>
/// The player against a model engine and a model Apple Music in virtual time, driven by a seeded random. What must always hold is checked after
/// every step. One run again: LC_REPLAY=hectic:123 dotnet test tests --filter PlayerStress. Many runs: LC_STRESS=10000, per scenario.
/// </summary>
public class PlayerStressTests(ITestOutputHelper output)
{
    private static readonly string[] Scenarios = ["calm", "listening", "hectic", "faults"];

    public static IEnumerable<object[]> Seeds() => from s in Scenarios from n in Enumerable.Range(1, 40) select new object[] { s, n };

    [Theory, MemberData(nameof(Seeds))] public void TheRulesHold(string scenario, int seed)
    {
        var sim = new Sim(scenario, seed);
        sim.Run();
        Assert.True(sim.Violations.Count == 0, string.Join("\n\n", sim.Violations.Values));
    }

    [Fact] public void Replay()
    {
        if (Environment.GetEnvironmentVariable("LC_REPLAY")?.Split(':') is not [var scenario, var seed]) return;
        var sim = new Sim(scenario, int.Parse(seed));
        sim.Run();
        Assert.True(sim.Violations.Count == 0, string.Join("\n\n", sim.Violations.Values));
    }

    [Fact] public void Stress()
    {
        if (!int.TryParse(Environment.GetEnvironmentVariable("LC_STRESS"), out var seeds)) return;
        var first = int.TryParse(Environment.GetEnvironmentVariable("LC_FIRST"), out var f) ? f : 1000;
        var total = new Totals();
        var found = new ConcurrentDictionary<string, (int Count, string Scenario, int Seed, string Text)>();
        var unobserved = new ConcurrentQueue<string>();
        EventHandler<UnobservedTaskExceptionEventArgs> note = (_, e) => unobserved.Enqueue(e.Exception.ToString());
        TaskScheduler.UnobservedTaskException += note;
        var watch = System.Diagnostics.Stopwatch.StartNew();
        var jobs = from n in Enumerable.Range(first, seeds) from s in Scenarios select (s, n);
        Parallel.ForEach(jobs, new ParallelOptions { MaxDegreeOfParallelism = Environment.ProcessorCount }, job =>
        {
            var sim = new Sim(job.s, job.n);
            sim.Run();
            total.Add(sim);
            foreach (var (key, text) in sim.Violations)
                found.AddOrUpdate(key, (1, job.s, job.n, text), (_, was) => job.n < was.Seed ? (was.Count + 1, job.s, job.n, text) : (was.Count + 1, was.Scenario, was.Seed, was.Text));
        });
        GC.Collect();
        GC.WaitForPendingFinalizers();
        TaskScheduler.UnobservedTaskException -= note;
        var report = total.Text() + $"unobserved task exceptions {unobserved.Count} {unobserved.FirstOrDefault()}, took {watch.Elapsed.TotalSeconds:0} s\n" +
            string.Concat(found.OrderBy(v => v.Key).Select(v => $"\n## {v.Key}: {v.Value.Count} runs\n{v.Value.Text}\n"));
        output.WriteLine(report);
        if (Environment.GetEnvironmentVariable("LC_REPORT") is { } file) File.WriteAllText(file, report);
        Assert.True(found.IsEmpty && unobserved.IsEmpty, report);
    }

    private sealed class Totals
    {
        private static readonly double[] Edges = [0, 0.1, 0.3, 1, 3, double.MaxValue];
        private long runs, actions, changes;
        private double seconds;
        private readonly Dictionary<string, (int[] Buckets, double Max)> heard = [];
        private readonly Dictionary<string, int> checks = [];

        public void Add(Sim s)
        {
            lock (this)
            {
                (runs, actions, changes, seconds) = (runs + 1, actions + s.Actions, changes + s.SongChanges, seconds + s.T);
                foreach (var (kind, time) in s.Bleeds)
                {
                    var (buckets, max) = heard.TryGetValue(kind, out var h) ? h : (new int[Edges.Length], 0);
                    buckets[Array.FindIndex(Edges, e => time <= e + 1e-6)]++;
                    heard[kind] = (buckets, Math.Max(max, time));
                }
                foreach (var (what, n) in s.Checks) checks[what] = checks.GetValueOrDefault(what) + n;
            }
        }

        public string Text() => $"runs {runs}, simulated {seconds / 3600:0} h ({seconds / 60:0} min), actions {actions}, song changes {changes}\n" +
            "checks: " + string.Join(", ", checks.OrderBy(c => c.Key).Select(c => $"{c.Key} {c.Value}")) + "\n" +
            "own next song heard, per transition (0 | <=0.1 | <=0.3 | <=1 | <=3 | more), max:\n" +
            string.Concat(heard.OrderBy(h => h.Key).Select(h => $"  {h.Key}: {string.Join(" | ", h.Value.Buckets)}, max {h.Value.Max:0.00} s\n"));
    }

    // MARK: Virtual time

    private sealed class Sim : SynchronizationContext
    {
        public double T;
        public readonly Random R;
        public readonly string Scenario;
        private readonly int seed;
        private readonly Queue<(SendOrPostCallback, object?)> posts = new();
        private readonly PriorityQueue<Action, (double, long)> timers = new();
        private long order;
        private readonly Queue<string> trace = new();
        private static readonly int Kept = int.TryParse(Environment.GetEnvironmentVariable("LC_TRACE"), out var n) ? n : 40;
        public readonly Dictionary<string, string> Violations = [];
        public readonly List<(string Kind, double Time)> Bleeds = [];
        public readonly Dictionary<string, int> Checks = [];
        public int Actions, SongChanges;

        public readonly Song[] Library;
        public readonly Engine Local;
        public readonly Music Apple;
        public readonly Player Player;
        public readonly bool Faulty, Calm;
        /// <summary>Faults are held back while the place after one is checked.</summary>
        public bool Spared;
        private readonly RoutePreference preference;
        private bool? follows = true;
        private bool autoplay = true;

        public Sim(string scenario, int seed)
        {
            (Scenario, this.seed) = (scenario, seed);
            R = new(seed * 31 + Array.IndexOf(Scenarios, scenario));
            (Faulty, Calm) = (scenario == "faults", scenario == "calm");
            preference = Chance(0.8) ? RoutePreference.PreferLocal : RoutePreference.AppleMusicOnly;
            var words = "Alder Birch Cedar Dogwood Elm Fir Ginkgo Hazel Ivy Juniper Katsura Larch Maple Nutmeg Oak Pine Quince Rowan Spruce Teak Upas Viburnum Willow Yew Acacia Bamboo Cypress Damson Ebony Fig".Split(' ');
            Library = new Song[words.Length];
            for (var i = 0; i < words.Length; i++)
            {
                var length = Math.Round(Chance(0.07) ? U(200, 420) : !Calm && Chance(0.05) ? U(6, 20) : U(20, 70));
                int album = i / 6, number = i % 6 + 1;
                // The last six are only in the catalogue: Apple Music's own choices.
                var known = i < words.Length - 6;
                var entry = known && Chance(0.12) ? null : Make.Entry(words[i], album: "Album" + album, number: number, seconds: length, id: words[i]);
                var track = entry == null || (known && Chance(0.55)) ? Make.Track(words[i], album: "Album" + album, number: number, seconds: length, path: "/m/" + words[i] + ".flac") : null;
                Library[i] = new(i, words[i], "Album" + album, album, number, length, entry, track);
            }
            Local = new(this);
            Apple = new(this);
            Player = new(Local, Apple, () => T)
            {
                FollowsAutoplay = () => autoplay,
                FollowsMusic = () => follows == true,
                PlayCounted = t => counts[t.Path] = counts.GetValueOrDefault(t.Path) + 1,
                CurrentSource = i => i.Stream is { } e ? QueueBuilder.Rematched(i, Library.First(s => s.Title == e.TrackId).Track, preference) : i,
            };
            Player.Changed += () => Note($"changed: {Describe()}");
        }

        public bool Chance(double p) => R.NextDouble() < p;
        public double U(double a, double b) => a + R.NextDouble() * (b - a);
        public void Note(string text)
        {
            trace.Enqueue($"{T,9:0.00} {text}");
            if (trace.Count > Kept) trace.Dequeue();
        }
        private string Describe() => $"{Player.Status} {Player.Index}/{Player.Queue.Count} {Player.Current?.Title}:{Player.Route} at {Player.Elapsed:0.00}/{Player.Duration:0} {Player.Message}";

        public void Count(string what) => Checks[what] = Checks.GetValueOrDefault(what) + 1;
        public void Broken(int invariant, string what)
        {
            var key = $"invariant {invariant}, {what}";
            if (!Violations.ContainsKey(key))
                Violations[key] = $"{key}\nLC_REPLAY={Scenario}:{seed} at {T:0.00}: {Describe()}\nengine: {Local}\nApple Music: {Apple}\n{string.Join("\n", trace)}";
        }

        public override void Post(SendOrPostCallback d, object? state) => posts.Enqueue((d, state));
        public override void Send(SendOrPostCallback d, object? state) => d(state);
        public void After(double seconds, Action a) => timers.Enqueue(a, (T + seconds, order++));

        public Task Delay(double seconds, CancellationToken cancel = default)
        {
            var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            if (cancel.IsCancellationRequested) done.SetCanceled(cancel);
            else
            {
                var registration = cancel.Register(() => done.TrySetCanceled(cancel));
                After(seconds, () => { registration.Dispose(); done.TrySetResult(); });
            }
            return done.Task;
        }

        private void Drain() { while (posts.TryDequeue(out var p)) p.Item1(p.Item2); }
        private void Do(Action a)
        {
            try { a(); Drain(); }
            catch (Exception e) { Broken(9, $"{e.GetType().Name} escaped: {e.TargetSite?.Name}"); Note(e.ToString()); }
        }

        private void Advance(double to)
        {
            while (T < to - 1e-9)
            {
                var step = Math.Min(0.02, to - T);
                T += step;
                while (timers.TryPeek(out var a, out var due) && due.Item1 <= T) { timers.Dequeue(); Do(a); }
                Do(() => { Local.Update(step); Apple.Update(step); });
            }
        }

        [ThreadStatic] private static Sim? running;
        static Sim()
        {
            // Also what ends up in a task that nobody waits for.
            AppDomain.CurrentDomain.FirstChanceException += (_, e) =>
            {
                if (running is not { } sim || e.Exception is OperationCanceledException or StreamException or IOException or UnauthorizedAccessException) return;
                running = null;
                sim.Broken(9, $"{e.Exception.GetType().Name} thrown");
                sim.Note(e.Exception.Message + "\n" + Environment.StackTrace);
                running = sim;
            };
        }

        public void Run()
        {
            var previous = Current;
            SetSynchronizationContext(this);
            running = this;
            try
            {
                var end = U(400, 900);
                double nextTick = 0, nextAction = 1;
                while (T < end && Violations.Count == 0)
                {
                    Advance(T + (Player.IsHandingOver ? 0.02 : U(0.02, 0.1)));
                    if (T >= nextTick) { Do(Player.Tick); nextTick = T + (Player.IsHandingOver ? 0.02 : U(0.09, 0.11)); }
                    Check();
                    if (T >= nextAction && script == null) { nextAction = T + Pace(); Do(Act); Check(); }
                }
                Finish();
            }
            finally { running = null; SetSynchronizationContext(previous); }
        }

        // MARK: The user

        private double Pace() => Scenario switch
        {
            "calm" => U(20, 120),
            "listening" => Chance(0.1) ? U(0.1, 2) : U(4, 60),
            _ => Chance(0.5) ? U(0.02, 1) : Chance(0.8) ? U(1, 8) : U(15, 70),
        };

        private QueueItem Item(Song s)
        {
            if (s.Entry is not { } e) return QueueItem.Of(s.Track!);
            var route = QueueBuilder.Route(s.Track != null, true, preference)!.Value;
            // A song with both can be asked for either way.
            if (!Calm && s.Track != null && Chance(0.15)) route = route == PlaybackRoute.Local ? PlaybackRoute.AppleMusic : PlaybackRoute.Local;
            return QueueItem.Of(e, s.Track, route, "p");
        }

        private List<QueueItem> SomeSongs(int most)
        {
            var count = R.Next(1, most + 1);
            var at = R.Next(24);
            // Often songs of one album in their order, which Apple Music joins by itself.
            var songs = Chance(0.5) ? Enumerable.Range(at, count).Select(i => Library[i % 24]) : Library.Take(24).OrderBy(_ => R.Next()).Take(count);
            return songs.Select(Item).ToList();
        }

        private void User(string what, Action a, bool moves = true)
        {
            Actions++;
            Note("user: " + what);
            lastAction = T;
            if (moves) moved = true;
            stopped = null;
            Do(a);
        }

        private void Act()
        {
            var n = Player.Queue.Count;
            if (Calm)
            {
                if (Player.Status == PlaybackStatus.Idle) StartCalm();
                // What comes now has been decided already then, and is not heard yet.
                else if (Player.Status == PlaybackStatus.Preparing || Player.Elapsed < 3) return;
                else if (Chance(0.12)) { var songs = SomeSongs(2).Where(x => Player.Queue.All(q => q.Title != x.Title)).ToList(); var next = Chance(0.5); User(next ? "play next" : "enqueue", () => { if (next) Player.PlayNext(songs); else Player.Enqueue(songs); }, false); }
                else if (Chance(0.05)) { var i = Player.Index + 1; if (i < n) User("remove " + i, () => Player.Remove(i), false); }
                else if (Chance(0.05)) User("refresh", Player.RefreshSources, false);
                return;
            }
            if (Player.Status == PlaybackStatus.Idle && Chance(0.6)) { PlaySome(); return; }
            var pick = R.Next(Scenario == "listening" ? 40 : 100);
            switch (pick)
            {
                case 0 or 1 or 2: User("toggle pause", Player.TogglePause, false); break;
                case 3 or 4 or 5: User("next", Player.Next); break;
                case 6: User("previous", Player.Previous); break;
                case 7 or 8: var j = R.Next(Math.Max(1, n)); User("jump " + j, () => Player.Jump(j)); break;
                case 9 or 10 or 11 or 12:
                    var to = Chance(0.6) ? Player.Duration - U(0, 14) : U(0, Math.Max(1, Player.Duration));
                    User($"seek {to:0.0}", () => Player.Seek(to)); break;
                case 13: var songs = SomeSongs(3); User("play next " + songs[0].Title, () => Player.PlayNext(songs), false); break;
                case 14: var more = SomeSongs(3); User("enqueue", () => Player.Enqueue(more), false); break;
                case 15: var r = R.Next(Math.Max(1, n)); User("remove " + r, () => Player.Remove(r), false); break;
                case 16: int a = R.Next(Math.Max(1, n)), b = R.Next(Math.Max(1, n)); User($"move {a} {b}", () => Player.MoveUpcoming(a, b), false); break;
                case 17: User("clear upcoming", Player.ClearUpcoming, false); break;
                case 18 or 19: var mode = (RepeatMode)R.Next(4); User("repeat " + mode, () => Player.Repeat = mode, false); break;
                case 20:
                    var s = Library[R.Next(24)];
                    if (s.Entry != null) s.Track = s.Track == null ? Make.Track(s.Title, album: s.Album, number: s.Number, seconds: s.Length, path: "/m/" + s.Title + ".flac") : null;
                    User("refresh sources, " + s.Title, Player.RefreshSources, false); break;
                case 21: if (Player.Status == PlaybackStatus.Playing) script = LongPause(); break;
                case 22: User("stop", Stop); break;
                case 23 or 24: PlaySome(); break;
                case 25 or 26: User("pause in Apple Music", Apple.UserPauses); break;
                case 27: User("play in Apple Music", Apple.UserPlays); break;
                case 28 or 29: var chosen = Chance(0.3) && Player.Current?.Stream is { } e ? Library.First(x => x.Title == e.TrackId) : Library[R.Next(Library.Length)]; User("chooses " + chosen.Title + " in Apple Music", () => Apple.UserChooses(chosen)); break;
                case 30: if (Chance(0.3)) User("closes Apple Music", Apple.UserCloses); break;
                case 31: var at = R.NextDouble(); User("seeks in Apple Music", () => Apple.UserSeeks(at)); break;
                case 32: follows = R.Next(3) switch { 0 => true, 1 => false, _ => null }; User("follows music " + follows, () => Player.FollowsMusic = follows == null ? null : () => follows == true, false); break;
                case 33: autoplay = Chance(0.5); Note("follows autoplay " + autoplay); break;
                // Otherwise the songs play on.
                default: if (Scenario != "listening" && Chance(0.3)) User("next", Player.Next); break;
            }
        }

        private void PlaySome()
        {
            var items = SomeSongs(8);
            // The same song twice.
            if (Chance(0.1)) items.Add(Item(Library.First(s => s.Title == items[0].Title)));
            var start = Chance(0.7) ? 0 : R.Next(items.Count);
            User($"play {string.Join(",", items.Select(i => $"{i.Title}:{i.Route}"))} from {start}", () => Player.Play(items, start));
        }

        private void Stop()
        {
            // What the user started in Apple Music while nothing played here is none of its business.
            var theirs = Apple.IsPlaying && (Player.Status == PlaybackStatus.Idle || Player.Route == PlaybackRoute.Local || Apple.Cur!.Origin == Origin.User || (Apple.Cur.Origin == Origin.Own && Player.Status == PlaybackStatus.Paused));
            // A known gap of the transport: a pause asked while its resume is still on the way does nothing.
            theirs |= Apple.IsResuming;
            if (Apple.IsResuming) Count("stop during a resume, not judged");
            Player.Stop();
            if (!theirs) stopped = T;
        }

        /// <summary>More than half a minute, so the DAC is given back.</summary>
        private IEnumerator<double> LongPause()
        {
            User("pauses for long", Player.TogglePause, false);
            yield return T + U(31, 50);
            if (Player.Status == PlaybackStatus.Paused) User("resumes", Player.TogglePause, false);
        }

        // MARK: What must hold

        private IEnumerator<double>? script;
        private bool handingOver, refused;
        private double wake, wrongSince, idleSince, movedAt, lastAction = -100, preparingSince = -1, standingSince, standing = -1, shown;
        private double? stopped;
        private bool moved = true;
        private (long, int) shownKey;
        private readonly Dictionary<string, int> counts = [];
        private sealed record Fault(long Id, int Index, double Place, string Queue, double At);
        private Fault? fault;
        private (Instance Old, Instance New, string Kind, double At, bool Enforced)? bleed;
        private List<string> queueBefore = [];
        private int indexBefore;
        private long currentBefore;

        private string Titles() => string.Join(",", Player.Queue.Where(i => !i.IsAutoplay && !i.IsFollowed).Select(i => i.Title));

        private void Check()
        {
            if (script != null && T >= wake)
            {
                running = this;
                if (script.MoveNext()) wake = script.Current;
                else (script, Spared) = (null, false);
            }
            var status = Player.Status;
            var idle = status == PlaybackStatus.Idle;
            if (Player.Current is { } c && c.Id != currentBefore)
            {
                currentBefore = c.Id;
                SongChanges++;
                if (c.IsFollowed) Count("followed songs"); else if (c.IsAutoplay) Count("autoplay songs");
            }
            if (Player.IsHandingOver != handingOver && (handingOver = !handingOver)) Count("hand-overs");

            if (Local.Holds && Apple.Holds) Broken(1, "both hold the DAC");
            if (idle ? Player.Index != -1 : Player.Index < 0 || Player.Index >= Player.Queue.Count || Player.Current == null) Broken(2, idle ? "index while idle" : "index out of the queue");

            if (status != PlaybackStatus.Preparing) preparingSince = -1;
            else if (preparingSince < 0) preparingSince = T;
            else if (T - preparingSince > 30) Broken(3, "stays preparing");
            // The song that the engine plays is the one that is shown.
            if (status != PlaybackStatus.Playing || Player.Route != PlaybackRoute.Local || Local.Sounding is not { } heard || heard == Player.Current?.Title) wrongSince = T;
            else if (T - wrongSince > 1) Broken(2, "another song is shown than the engine plays");
            var elapsed = Player.Elapsed;
            if (status != PlaybackStatus.Playing || Player.Route != PlaybackRoute.Local || Math.Abs(elapsed - standing) > 0.001 || lastAction > standingSince) (standing, standingSince) = (elapsed, T);
            else if (T - standingSince > 5) Broken(3, "a file stands still");

            if (elapsed < 0 || (Player.Duration > 0 && elapsed > Player.Duration + 1e-6)) Broken(4, "time outside the song");
            var key = (Player.Current?.Id ?? -1, Player.Route == PlaybackRoute.Local ? Local.Serial : Apple.Moves);
            // The player hears of it with its next tick.
            if (moved || key != shownKey) movedAt = T;
            var seen = Player.Shown;
            if (!idle && T > movedAt + (Player.Route == PlaybackRoute.Local ? 0.25 : 2.5) && seen < shown - 0.05)
            {
                Note($"shown {shown:0.00} then {seen:0.00}, elapsed {elapsed:0.00}");
                Broken(4, $"{Player.Route} time goes back");
            }
            (shown, shownKey, moved) = (seen, key, false);

            if (stopped is { } since && T > since + 3 && (Local.Holds || Apple.Holds)) Broken(5, (Local.Holds ? "the engine" : "Apple Music") + " holds the DAC after stop");
            if (stopped is { } s5 && T > s5 + 3) Count("after stop");

            CheckBleed();
            CheckFault();
            if (Calm) CheckOrder();
        }

        /// <summary>The song that was to be heard to its end when the player asked for the next one.</summary>
        public Instance? asked;

        /// <summary>Apple Music has gone on to a song of its own.</summary>
        public void GoesOn(Instance old, Instance own, bool atOnce)
        {
            // The player has asked for its next song a moment before Apple Music goes on.
            if (Apple.PlaysOut && Player is { Status: PlaybackStatus.Preparing, Route: PlaybackRoute.AppleMusic, Current: { Stream: { } wanted } } && asked == old && wanted.TrackId != own.Song.Title)
            {
                FinishBleed();
                bleed = (old, own, "a stream was asked for a moment before", T, true);
                return;
            }
            if (Player.Status != PlaybackStatus.Playing || Player.Route != PlaybackRoute.AppleMusic || Player.Current is not { IsFollowed: false, IsAutoplay: false } current || current.Stream?.TrackId != old.Song.Title) return;
            if (!Apple.PlaysOut || Player.Upcoming is not { } next || ReferenceEquals(next, current) && Player.Repeat != RepeatMode.One) return;
            // The wanted song, by itself.
            var expected = next.Route == PlaybackRoute.AppleMusic && next.Stream != null && Player.Repeat != RepeatMode.One && Player.Queue.ToList().IndexOf(next) > Player.Index && old.Song.Entry != null && Apple.Follows(old.Song, next.Stream.TrackId);
            if (next.Stream?.TrackId == own.Song.Title && next.Route == PlaybackRoute.AppleMusic) return;
            Note($"measured: {current.Title} at {Player.Elapsed:0.00}, then {next.Title}:{next.Route} (index {Player.Index}/{Player.Queue.Count}, {Player.Repeat})");
            // The same song again cannot be told from its title; the player waits a moment to see that it is not the next one's place.
            var again = own.Song == old.Song;
            var kind = again ? "the same song again" : next.Route == PlaybackRoute.Local ? "a file follows" : expected ? atOnce ? "not the album's next, told at once" : "not the album's next, told in steps" : "a stream follows that does not join";
            FinishBleed();
            bleed = (old, own, kind, T, !again && (!expected || atOnce));
        }

        private void CheckBleed()
        {
            if (bleed is not { } b) return;
            if (lastAction > b.At - 3 || Local.FailedAt > b.At - 3) bleed = null;
            else if (Apple.Cur != b.New || !Apple.IsPlaying || T > b.At + 8) FinishBleed();
        }

        private void FinishBleed()
        {
            if (bleed is not { } b) return;
            bleed = null;
            Bleeds.Add((b.Kind, b.New.Heard));
            Note($"{b.New.Song.Title} of Apple Music's own choice was heard {b.New.Heard:0.00} s since {b.At:0.00}");
            if (b.Enforced && b.New.Heard > 0.1) Broken(6, b.Kind);
        }

        public void EngineFailed(double place)
        {
            // Right after something was asked, the place that counts may be the one asked for, not the engine's.
            if (Player.Current is not { } c || Player.Route != PlaybackRoute.Local || T - lastAction < 1) return;
            fault = new(c.Id, Player.Index, place, Titles(), T);
            refused = false;
        }

        /// <summary>The engine asked for the DAC while Apple Music still had it.</summary>
        public void Refused()
        {
            Count("engine refused for Apple Music");
            refused = true;
        }

        private void CheckFault()
        {
            if (fault is not { } f || Player.Status == PlaybackStatus.Preparing || Local.State.State == EngineState.Failed) return;
            fault = null;
            if (lastAction >= f.At || script != null) return;
            if (Titles() != f.Queue) Broken(7, "the queue changed");
            // Otherwise the player has gone on with another source or song.
            if (Player.Status != PlaybackStatus.Paused || Player.Message == null || Player.Current?.Id != f.Id) return;
            if (Player.Index != f.Index) Broken(7, "not the same song");
            // Giving up is only right when somebody else has the DAC, not a song that the player itself asked for.
            if (refused && Apple.Cur is { Origin: Origin.Player } && T - lastAction > 3) Broken(1, "the engine gives up while Apple Music has the DAC for a song of the queue");
            Spared = true;
            script = Resume(f);
            wake = 0;
        }

        private IEnumerator<double> Resume(Fault f)
        {
            yield return T + U(0.5, 8);
            // A file that stays unreadable has no place to go on from.
            if (Library.First(s => s.Title == Player.Queue[f.Index].Title).IsBroken && Player.Current?.Route == PlaybackRoute.Local) yield break;
            // Apple Music may have taken over meanwhile, by what was done there.
            if (Player.Status != PlaybackStatus.Paused || Player.Current?.Id != f.Id || f.Place > Player.Duration - 1.5) yield break;
            User("plays again after the fault", Player.TogglePause, false);
            var end = T + 40;
            while (Player.Status == PlaybackStatus.Preparing && T < end) yield return T;
            Count("resumed after a fault");
            if (Player.Status != PlaybackStatus.Playing || Player.Current?.Title != Player.Queue[f.Index].Title) { Broken(7, "does not play again"); yield break; }
            if (Math.Abs(Player.Elapsed - f.Place) > 1.5) Broken(7, "another place is shown");
            if (f.Place > Player.Duration - 7) yield break;
            var start = T;
            yield return T + 3;
            var place = Player.Route == PlaybackRoute.Local ? Local.Position : Apple.Cur?.Played ?? -1;
            if (Player.Status == PlaybackStatus.Playing && Player.Current?.Id == f.Id && Math.Abs(place - (T - start) - f.Place) > 1.5) Broken(7, $"{Player.Route} plays from another place");
        }

        // MARK: Calm runs: the order of the queue, each song to its end

        private readonly List<(Instance Heard, string Title)> played = [];
        private RepeatMode calmRepeat;
        private double startedAt;

        private void StartCalm()
        {
            var items = SomeSongs(7);
            // Nothing twice, so what is heard says which song it was.
            items = items.DistinctBy(i => i.Title).ToList();
            calmRepeat = Chance(0.1) ? RepeatMode.All : Chance(0.05) ? RepeatMode.One : RepeatMode.Off;
            autoplay = Chance(0.5);
            var start = Chance(0.8) ? 0 : R.Next(items.Count);
            JudgeOrder();
            played.Clear();
            User($"play {string.Join(",", items.Select(i => $"{i.Title}:{i.Route}"))} from {start}, repeat {calmRepeat}", () => { Player.Repeat = calmRepeat; Player.Play(items, start); });
            (queueBefore, indexBefore) = (items.Select(i => i.Title).ToList(), start);
        }

        private void CheckOrder()
        {
            var sounding = Player.Route == PlaybackRoute.Local ? Local.Cur : Player.Route == PlaybackRoute.AppleMusic ? Apple.Cur : null;
            if (Player.Current is { IsAutoplay: false, IsFollowed: false } c && Player.Status == PlaybackStatus.Playing && sounding != null && sounding.Song.Title == c.Title && sounding.Heard > 0.15 && !played.Any(p => p.Heard == sounding)
                // Apple Music's own choice can be the last song once more, which has not been asked for here.
                && !(sounding.Origin == Origin.Own && calmRepeat != RepeatMode.One && played.Count > 0 && played[^1].Title == c.Title))
            {
                var last = played.Count > 0 ? played[^1].Title : null;
                var at = last == null ? -1 : queueBefore.IndexOf(last);
                var expected = last == null ? queueBefore[indexBefore] : calmRepeat == RepeatMode.One ? last : at + 1 < queueBefore.Count ? queueBefore[at + 1] : calmRepeat == RepeatMode.All ? queueBefore[0] : null;
                if (c.Title != expected) Note($"{c.Title} started, expected {expected} after {last} of {string.Join(",", queueBefore)}");
                if (c.Title != expected) Broken(8, "out of order");
                played.Add((sounding, c.Title));
                Count("calm songs started");
                startedAt = T;
            }
            // By now the one before has had all its time, also its tail.
            if (played.Count > 1 && T > startedAt + 3) Judge(played[^2].Heard);
            if (Player.Status != PlaybackStatus.Idle) idleSince = T;
            // The queue as it was while the last song was the current one says what comes after it.
            if (Player.Status is PlaybackStatus.Playing or PlaybackStatus.Paused && (played.Count == 0 || Player.Current is { IsAutoplay: true } || Player.Current?.Title == played[^1].Title)) queueBefore = Player.Queue.Where(i => !i.IsAutoplay).Select(i => i.Title).ToList();
            else if (played.Count > 0 && T > lastAction + 5 && T > idleSince + 3)
            {
                if (calmRepeat != RepeatMode.Off || played[^1].Title != queueBefore[^1]) Broken(8, "ended before the last song");
                JudgeOrder();
                played.Clear();
            }
        }

        private void JudgeOrder()
        {
            if (Player.Status == PlaybackStatus.Idle && played.Count > 0 && T > idleSince + 3) Judge(played[^1].Heard);
        }

        private void Judge(Instance i)
        {
            if (i.Judged) return;
            i.Judged = true;
            var need = i.IsStream && !Apple.PlaysOut ? i.Length - 1 : i.Length * 0.99;
            Count("calm songs judged");
            if (i.Heard < need - 0.05) Note($"{i.Song.Title} heard {i.Heard:0.00} of {i.Length:0.00}, plays out {Apple.PlaysOut}, lag {i.Lag:0.00}, played {i.Played:0.00}");
            if (i.Heard < need - 0.05) Broken(8, $"{(i.IsStream ? "stream" : "file")} not heard to its end");
            if (!i.IsStream && counts.GetValueOrDefault("/m/" + i.Song.Title + ".flac") == 0) Broken(8, "no play counted");
        }

        private void Finish()
        {
            FinishBleed();
            // A start that is still under way is waited for, as the app would.
            Do(Player.Stop);
            Advance(T + 30);
        }
    }

    private sealed class Song(int index, string title, string album, int albumNumber, int number, double length, MusicEntry? entry, LibraryTrack? track)
    {
        public readonly int Index = index, AlbumNumber = albumNumber, Number = number;
        public readonly string Title = title, Album = album;
        public readonly double Length = length;
        public readonly MusicEntry? Entry = entry;
        public LibraryTrack? Track = track;
        /// <summary>The file cannot be read any more.</summary>
        public bool IsBroken;
    }

    private enum Origin { Player, User, Own }

    /// <summary>One time a song is played.</summary>
    private sealed class Instance(Song song, double length, bool isStream)
    {
        public readonly Song Song = song;
        public readonly double Length = length;
        public readonly bool IsStream = isStream;
        public double Played, HeardTo, Heard, Lag, Early, Born, Old, Vague, Nameless, Offset;
        public bool Silent, Judged;
        public Origin Origin;
        public string? TrackId;
        public Instance? Before;
    }

    // MARK: The engine

    private sealed class Engine(Sim sim) : ILocalTransport
    {
        private EngineState state;
        private EngineError error;
        private long token, ended, nextToken;
        private string? next;
        private double busyUntil;
        private (string What, Action Run)? busy;
        private readonly Queue<(string What, double Time, Action Start, Action Run)> commands = new();
        public Instance? Cur;
        public bool Holds;
        public double Position, FailedAt = -100;
        private double duration;
        /// <summary>Counts what moves the place.</summary>
        public int Serial;

        /// <summary>The device is open or about to be.</summary>
        public bool Wants => (Holds && state is not EngineState.Stopped) || busy?.What == "open" || commands.Any(c => c.What == "open");
        public string? Sounding => state == EngineState.Playing && Holds && busy == null ? Cur?.Song.Title : null;
        public double Remaining => state == EngineState.Playing ? duration - Position : double.MaxValue;
        public LocalState State => new(state, error, token, ended, state == EngineState.Stopped ? 0 : Position, duration, null, null, 0, 0);
        public override string ToString() => $"{state} {error} {Cur?.Song.Title} {Position:0.00}/{duration:0} holds {Holds} token {token} next {next} busy {busy?.What}";

        private Song Of(string path) => sim.Library.First(s => "/m/" + s.Title + ".flac" == path);

        private void Command(string what, double time, Action start, Action run)
        {
            commands.Enqueue((what, time, start, run));
            Next();
        }

        private void Next()
        {
            while (busy == null && commands.TryDequeue(out var c))
            {
                c.Start();
                if (c.Time <= 0) { c.Run(); continue; }
                (busy, busyUntil) = ((c.What, c.Run), sim.T + c.Time);
            }
        }

        private void Open(double start, long with, Song song) => Command("open", sim.Chance(0.5) ? sim.U(0, 0.1) : sim.U(0, 0.8), () =>
        {
            duration = song.Length;
            (state, error, ended, token) = (EngineState.Opening, EngineError.None, 0, with);
            Position = start > 0 && start < duration ? start : 0;
            Cur = new(song, duration, false) { Played = Position };
        }, () =>
        {
            var spoil = sim.Faulty && !sim.Spared;
            if (spoil && sim.Chance(0.01)) song.IsBroken = true;
            if (song.IsBroken) Fail(EngineError.File);
            else if (spoil && sim.Chance(0.02)) Fail(sim.Chance(0.5) ? EngineError.DeviceInUse : EngineError.NoDevice);
            else if (!Holds && sim.Apple.Holds) { sim.Note("engine: Apple Music has the DAC"); Fail(EngineError.DeviceInUse); sim.Refused(); }
            else (state, Holds) = (EngineState.Playing, true);
            sim.Note($"engine: {state} {song.Title} at {Position:0.00} {error}");
        });

        private void Fail(EngineError e)
        {
            (state, error, Holds, FailedAt) = (EngineState.Failed, e, false, sim.T);
            sim.Note($"engine: fails, {e}");
            sim.EngineFailed(Position);
        }

        public void Play(string path, double start, long with)
        {
            sim.Note($"player: play {path} at {start:0.00}");
            Serial++;
            commands.Clear();
            next = null;
            nextToken = 0;
            (state, error, ended) = (EngineState.Opening, EngineError.None, 0);
            Open(start, with, Of(path));
        }

        public void SetNext(string? path, long with) => Command("next", 0, () => { }, () => (next, nextToken) = (path, with));
        public void Prepare(string path) { }
        public void Pause() => Command("pause", 0, () => { }, () => { if (state == EngineState.Playing) state = EngineState.Paused; });
        public void Resume() => Command("resume", 0, () => { }, () =>
        {
            if (state != EngineState.Paused) return;
            if (Holds) state = EngineState.Playing;
            else if (Cur != null) Open(Position, token, Cur.Song);
        });
        public void Seek(double seconds)
        {
            Serial++;
            Command("seek", 0, () => { }, () => { if (state is EngineState.Playing or EngineState.Paused) Position = Math.Clamp(seconds, 0, duration - 0.05); });
        }
        public void Release() => Command("release", sim.U(0, 0.3), () => { }, () =>
        {
            if (state is not (EngineState.Playing or EngineState.Paused)) return;
            (state, Holds) = (EngineState.Paused, false);
        });

        public Task StopAsync()
        {
            sim.Note("player: stop the engine");
            var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            commands.Clear();
            // A stop that a new song overtakes waits for two seconds in the real engine.
            sim.After(2.1, () => done.TrySetResult());
            Command("stop", sim.U(0, 0.3), () => { }, () =>
            {
                (state, error, Holds, token, ended, next, nextToken) = (EngineState.Stopped, EngineError.None, false, 0, 0, null, 0);
                done.TrySetResult();
            });
            return done.Task;
        }

        public void Update(double dt)
        {
            if (busy is { } b && sim.T >= busyUntil) { busy = null; b.Run(); Next(); }
            if (state != EngineState.Playing || !Holds || busy != null) return;
            Position += dt;
            Cur!.Played += dt;
            Cur.Heard += dt;
            if (sim.Faulty && !sim.Spared && sim.Chance(dt / 300))
            {
                var e = sim.R.Next(3) switch { 0 => EngineError.File, 1 => EngineError.DeviceLost, _ => EngineError.NoDevice };
                if (e == EngineError.File && sim.Chance(0.5)) Cur.Song.IsBroken = true;
                Fail(e);
                return;
            }
            if (Position < duration) return;
            if (next != null && Of(next) is { IsBroken: false } song)
            {
                Position -= duration;
                duration = song.Length;
                (token, next, nextToken) = (nextToken, null, 0);
                Cur = new(song, duration, false) { Played = Position, Heard = Position };
                Serial++;
                sim.Note("engine: goes on to " + song.Title);
                return;
            }
            sim.Note("engine: ends " + Cur.Song.Title);
            (state, ended, token, Position, Holds) = (EngineState.Stopped, token, 0, 0, false);
        }
    }

    // MARK: Apple Music, with AMExclusive

    private sealed class Music : IStreamTransport
    {
        private readonly Sim sim;
        public readonly bool PlaysOutValue;
        private readonly double lead, follow, none;
        public Instance? Cur;
        private Instance? tail;
        private bool playing, stopped, sounding;
        private double keptUntil, announcedUntil, requested = -100, nextReport;
        private int orders;
        /// <summary>Counts what moves the place other than time: a jump or somebody there.</summary>
        public int Moves;
        public bool IsResuming;
        private string? prepared;
        private readonly Queue<TaskCompletionSource> waiting = new();
        private bool isBusy;
        private TaskCompletionSource? pressing;

        public Music(Sim sim)
        {
            this.sim = sim;
            PlaysOutValue = sim.Chance(0.75);
            lead = PlaysOutValue && sim.Chance(0.5) ? sim.U(1.5, 2.5) : 0;
            follow = sim.Chance(0.6) ? 0.9 : 0.3;
            none = sim.U(0, 0.4);
        }

        public bool PlaysOut => PlaysOutValue;
        public double StartLead => lead;
        public event Action? Changed { add { } remove { } }
        public bool IsPlaying => Cur != null && playing;
        public bool Holds => tail != null || sounding || sim.T < keptUntil;
        public bool HoldsDevice => IsPlaying || Holds;
        public override string ToString() => Cur == null ? $"closed, holds {Holds}" : $"{Cur.Song.Title} {Cur.Origin} {Cur.Played:0.00}/{Cur.Length:0.0} playing {playing} silent {Cur.Silent} heard {Cur.Heard:0.00} tail {tail?.Song.Title} holds {Holds}";

        public StreamNowPlaying? Current
        {
            get
            {
                if (Cur is not { } i) return null;
                var age = sim.T - i.Born;
                // Where it is gets corrected for a moment.
                var at = Math.Clamp(i.Played + (age < 1.5 && i.Played > 1 && i.Played < i.Length - 5 ? i.Offset : 0), 0, i.Length);
                if (age < i.Old && i.Before is { } b) return new(b.Song.Title, "Artist", b.Song.Album, b.Length, at, playing, stopped) { TrackId = b.TrackId };
                if (age < i.Vague) return new("Loading", "", "", 0, at, playing, stopped);
                if (age < i.Nameless) return new(i.Song.Title, "Artist", "", 0, at, playing, stopped) { TrackId = i.TrackId };
                return new(i.Song.Title, "Artist", i.Song.Album, i.Length, at, playing, stopped) { TrackId = i.TrackId };
            }
        }

        /// <summary>The system says that something changed, as the app hears of it.</summary>
        private void Notify() => sim.After(sim.U(0.001, 0.05), () =>
        {
            if (Current is { IsPlaying: true }) sim.Player.StreamStartedByUser();
            sim.Player.Tick();
        });

        private Instance Begin(Song song, Origin origin, bool inSteps = true)
        {
            var i = new Instance(song, song.Length + sim.U(-0.2, 0.2), true)
                { Origin = origin, Born = sim.T, Lag = PlaysOutValue ? sim.U(0.5, 1.5) : sim.U(0, 0.3), Before = Cur, Offset = sim.Chance(0.3) ? sim.U(-1, 1) : 0 };
            // In the logs of a real PC it goes on about a second before the place that it tells has come to the end, and that end is heard meanwhile.
            if (PlaysOutValue && sim.Chance(0.7)) (i.Early, i.Lag) = (sim.U(0.7, 1.3), sim.U(-0.3, 0));
            if (inSteps)
            {
                // Now and then the old texts stay for longer than the end of the old song is still heard.
                i.Old = origin == Origin.Own ? sim.U(0, sim.Chance(0.15) ? 0.9 : 0.25) : 0;
                i.Vague = i.Old + sim.U(0, 0.3);
                i.Nameless = i.Vague + sim.U(0, 0.3);
            }
            // A song that begins while the DAC is asked for is silent, unless there was a pause before it.
            i.Silent = playing && sim.T < announcedUntil;
            (Cur, playing, stopped, sounding) = (i, true, false, false);
            foreach (var t in new[] { i.Old, i.Vague, i.Nameless }) sim.After(t + 0.01, Notify);
            Notify();
            return i;
        }

        private void Pause()
        {
            if (!playing) return;
            // Asked for it, AMExclusive gives the DAC back at once.
            if (sounding && sim.T >= announcedUntil) keptUntil = sim.T + 2;
            (playing, sounding, announcedUntil) = (false, false, 0);
            Notify();
        }

        private void Play()
        {
            if (Cur == null || playing) return;
            if (Cur.Played >= Cur.Length) { Moves++; Begin(Cur.Song, Cur.Origin, false); return; }
            (playing, stopped) = (true, false);
            Notify();
        }

        private void Seek(double to)
        {
            if (Cur == null) return;
            Moves++;
            if (tail == Cur) tail = null;
            Cur.Played = Cur.HeardTo = Math.Clamp(to, 0, Cur.Length - 0.05);
            Notify();
        }

        public void Update(double dt)
        {
            if (tail is { } over)
            {
                over.Heard += Math.Min(dt, over.Length - over.HeardTo);
                over.HeardTo += dt;
                if (over.HeardTo >= over.Length) tail = null;
            }
            sounding = false;
            if (Cur is not { } i || !playing) return;
            if (i.Silent && sim.T >= announcedUntil) (i.Silent, i.Lag) = (false, Math.Max(0, 0.5 - i.Early));
            // AMExclusive waits while the DAC is taken, or keeps the song silent.
            if (i.Silent || sim.Local.Holds) return;
            sounding = true;
            i.Played += dt;
            // It is not heard before the end of the song before it.
            if (tail != null && tail != i && i.Played > i.Lag) (i.Lag, i.Early) = (i.Played, Math.Max(0, i.Early - i.Played + Math.Max(0, i.Lag)));
            var heard = Math.Clamp(i.Played - i.Lag, 0, i.Length);
            if (heard > i.HeardTo) { i.Heard += heard - i.HeardTo; i.HeardTo = heard; }
            if (sim.T >= nextReport) { nextReport = sim.T + sim.U(1, 4); Notify(); }
            if (i.Played >= i.Length - i.Early) GoOn(i);
        }

        private Song? Neighbour(Song s, int by) => sim.Library.Take(24).FirstOrDefault(x => x.AlbumNumber == s.AlbumNumber && x.Number == s.Number + by);

        private void GoOn(Instance i)
        {
            i.Played = i.Length;
            if (i.HeardTo < i.Length) tail = i;
            var song = Neighbour(i.Song, 1);
            if (song == null || !sim.Chance(follow)) song = sim.Chance(none) ? null : sim.Library[sim.Chance(0.5) ? sim.R.Next(24, sim.Library.Length) : sim.R.Next(sim.Library.Length)];
            // The same song once more is Apple Music moving its place.
            // So is a song that it begins while the player has given up and shows a kept place.
            if (song == i.Song || sim.Player.Status == PlaybackStatus.Paused) Moves++;
            if (song == null)
            {
                (playing, sounding) = (false, false);
                sim.Note("Apple Music: stops after " + i.Song.Title);
                Notify();
                return;
            }
            var atOnce = sim.Chance(0.5);
            var own = Begin(song, Origin.Own, !atOnce);
            sim.Note($"Apple Music: goes on to {song.Title} by itself{(own.Silent ? ", silent" : "")}{(atOnce ? "" : ", told in steps")}");
            sim.GoesOn(i, own, atOnce);
        }

        // What the user does there.

        public void UserPauses() { orders++; Moves++; Pause(); }
        public void UserPlays() { orders++; Moves++; if (Cur != null && !playing) Cur.Origin = Origin.User; Play(); }
        public void UserChooses(Song s) { orders++; Moves++; Begin(s, Origin.User); }
        public void UserSeeks(double part) => Seek(part * (Cur?.Length ?? 0));
        public void UserCloses()
        {
            orders++;
            Moves++;
            (Cur, tail, playing, sounding, keptUntil, announcedUntil) = (null, null, false, false, 0, 0);
            Notify();
        }

        // What the player asks for.

        public bool Follows(Song from, string to) => Neighbour(from, 1)?.Title == to;
        public bool Continues(QueueItem from, QueueItem to) => from.Stream != null && to.Stream != null && Follows(sim.Library.First(s => s.Title == from.Stream.TrackId), to.Stream.TrackId);

        private bool Shows(MusicEntry e) => Current is { } c && (c with { Duration = 0 }).Matches(e);

        private async Task<bool> Until(Func<bool> done, double seconds, CancellationToken cancel = default)
        {
            for (var end = sim.T + seconds; !done(); await sim.Delay(0.02, cancel)) if (sim.T > end) return false;
            return true;
        }

        private async Task Take(CancellationToken cancel)
        {
            if (!isBusy) { isBusy = true; return; }
            var turn = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var registration = cancel.Register(() => turn.TrySetCanceled(cancel));
            waiting.Enqueue(turn);
            try { await turn.Task; } finally { registration.Dispose(); }
        }

        private void Give()
        {
            while (waiting.TryDequeue(out var turn)) if (turn.TrySetResult()) return;
            isBusy = false;
        }

        private async Task Silence(MusicEntry wanted, bool isOver, Func<bool> isPressed, CancellationToken cancel)
        {
            if (!PlaysOut || Cur is not { } before || !playing) return;
            var place = before.Played;
            bool IsGone() => isOver || (Cur != before && Current is { } c && c.Title != before.Song.Title && c.Title != "Loading") || (Cur?.Played ?? 0) < place - 5;
            for (var end = sim.T + 1; !IsGone() && playing && !cancel.IsCancellationRequested && sim.T < end;)
            {
                Request();
                await Until(() => IsGone() || !playing, 0.25);
            }
            cancel.ThrowIfCancellationRequested();
            if (!playing) return;
            Request();
            if (IsGone()) { await sim.Delay(sim.U(0, 0.08)); Pause(); }
            _ = Stay();

            async Task Stay()
            {
                for (var end = sim.T + 6; sim.T < end && !cancel.IsCancellationRequested;)
                {
                    if (await Until(() => isPressed() || Shows(wanted) || cancel.IsCancellationRequested, 1.2)) return;
                    Request();
                }
            }
        }

        public async Task PlayAsync(QueueItem item, QueueItem? from, SongChange change, CancellationToken cancel)
        {
            orders++;
            // A start, also of the same song once more.
            Moves++;
            var e = item.Stream!;
            sim.Note($"player: Apple Music plays {e.TrackId}, {change}");
            // Only the end of a file may still be heard, when AMExclusive waits for the DAC.
            if (sim.Local.Wants && !(lead > 0 && sim.Local.Remaining <= lead + 0.15)) sim.Broken(1, "Apple Music is told to play while the engine has the DAC");
            var isPressed = false;
            if (change == SongChange.AtEnd && playing) sim.asked = Cur;
            if (change != SongChange.Cut) await Silence(e, change == SongChange.Over, () => isPressed, cancel);
            else if (PlaysOut && sim.T - requested < 1.5 && playing) Pause();
            await Take(cancel);
            try
            {
                if (pressing is { Task.IsCompleted: false } old) await Until(() => old.Task.IsCompleted, 4, cancel);
                var song = sim.Library.First(s => s.Title == e.TrackId);
                // The real transport goes by the title alone, which can still be the old one after Apple Music has gone on; then it resumes that other song.
                if (change != SongChange.Cut && Shows(e) && Cur is { } same && same.Song == song && !stopped)
                {
                    if (same.Played > 0.5 && tail != same) Seek(0);
                    await sim.Delay(sim.U(0.05, 0.6), cancel);
                    var again = Begin(same.Song, Origin.Player, false);
                    (again.TrackId, again.Before) = (e.TrackId, null);
                    return;
                }
                if (from != null && change == SongChange.Cut && Continues(from, item) && Shows(from.Stream!))
                {
                    await sim.Delay(sim.U(0.2, 1), cancel);
                    Begin(song, Origin.Player).TrackId = e.TrackId;
                    return;
                }
                // A song whose page is open is pressed at once.
                if (playing && prepared != e.TrackId) Pause();
                var total = prepared == e.TrackId ? sim.U(0.3, 1) : sim.U(0.3, 2.5);
                prepared = null;
                var outcome = !sim.Faulty || sim.Spared ? 0 : sim.R.Next(30);
                if (outcome == 1) { await sim.Delay(total, cancel); throw new StreamException("not found"); }
                var press = total * sim.U(0.3, 0.9);
                await sim.Delay(press, cancel);
                var done = pressing = new(TaskCreationOptions.RunContinuationsAsynchronously);
                Instance? begun = null;
                // From here on the song comes, whether it is still wanted or not.
                sim.After(total - press, () =>
                {
                    if (outcome != 2)
                    {
                        begun = Begin(song, Origin.Player);
                        sim.Note("Apple Music: begins " + song.Title);
                        // It takes the song and stops again.
                        if (outcome == 3) sim.After(sim.U(0.3, 1), () => { if (Cur == begun) Pause(); });
                    }
                    done.TrySetResult();
                });
                await Until(() => done.Task.IsCompleted, total + 1, cancel);
                if (begun == null) { await sim.Delay(6, cancel); throw new StreamException("did not start"); }
                await sim.Delay(Math.Max(0.02, begun.Vague), cancel);
                begun.TrackId = e.TrackId;
                pressing = null;
            }
            finally { isPressed = true; Give(); }
        }

        public async Task PrepareAsync(QueueItem item, CancellationToken cancel)
        {
            try
            {
                await Take(cancel);
                try { await sim.Delay(sim.U(0.3, 2), cancel); prepared = item.Stream!.TrackId; }
                finally { Give(); }
            }
            catch (OperationCanceledException) { }
        }

        public async Task PauseAsync()
        {
            sim.Note("player: Apple Music pause");
            if (!playing) return;
            var order = orders;
            await sim.Delay(sim.U(0.001, 0.1));
            if (orders == order) Pause();
        }

        public async Task WithdrawAsync()
        {
            sim.Note("player: Apple Music withdraw");
            var (order, press) = (orders, pressing);
            // The song before, which plays until the other one begins.
            if (press is { Task.IsCompleted: false }) Pause();
            // While the song is still coming, the DAC is asked for again and again, so that it does not get it.
            if (press != null)
                for (var end = sim.T + 6; !playing && orders == order && sim.T < end;)
                {
                    Request();
                    await Until(() => playing || orders != order, 0.25);
                }
            if (orders != order) return;
            await PauseAsync();
        }

        public async Task ResumeAsync()
        {
            sim.Note("player: Apple Music resume");
            var order = ++orders;
            IsResuming = !playing;
            if (sim.Local.Wants && !(lead > 0 && sim.Local.Remaining <= lead + 0.15)) sim.Broken(1, "Apple Music is resumed while the engine has the DAC");
            await sim.Delay(sim.U(0.001, 0.2));
            IsResuming = false;
            if (orders == order) Play();
        }

        public async Task ReleaseAsync(bool atEnd)
        {
            sim.Note($"player: Apple Music release, at end {atEnd}");
            var order = orders;
            if (atEnd) Request();
            var wasPlaying = playing;
            await PauseAsync();
            if (!atEnd && wasPlaying) await sim.Delay(0.05);
            if (!atEnd) tail = null;
            await Until(() => tail == null || orders != order, 6);
            await sim.Delay(sim.U(0.001, 0.15));
            if (orders == order) keptUntil = 0;
        }

        private void Request()
        {
            announcedUntil = sim.T + 1.5;
            // A song of its own that has not been heard yet is kept back as well.
            if (tail != null && Cur is { Origin: Origin.Own, Heard: 0 } own) own.Silent = true;
        }

        public Task AnnounceAsync()
        {
            sim.Note("player: announce");
            requested = sim.T;
            if (PlaysOut) Request();
            return Task.CompletedTask;
        }

        // The real transport tells the new place at once, and moves the slider a moment later.
        public Task SeekAsync(double seconds)
        {
            sim.Note($"player: Apple Music seek {seconds:0.00}");
            Seek(seconds);
            return Task.CompletedTask;
        }

        public Task NextAsync() => Skip(1);
        public Task PreviousAsync() => Skip(-1);
        private async Task Skip(int by)
        {
            sim.Note("player: Apple Music skip " + by);
            orders++;
            await sim.Delay(sim.U(0.05, 0.6));
            if (Cur == null) return;
            var was = playing;
            Begin(Neighbour(Cur.Song, by) ?? sim.Library[sim.R.Next(sim.Library.Length)], Origin.Own);
            playing = was;
        }
    }
}
