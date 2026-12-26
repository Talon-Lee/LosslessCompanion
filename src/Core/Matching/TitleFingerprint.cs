using System.Collections.Concurrent;
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace LosslessCompanion;

/// <summary>A small set of tags that compares by content.</summary>
public sealed class TagSet : IEquatable<TagSet>
{
    public static readonly TagSet Empty = new([]);
    private readonly string key;
    public IReadOnlyList<string> Items { get; }

    private TagSet(string[] sorted) { Items = sorted; key = string.Join('\u001F', sorted); }
    public static TagSet Of(IEnumerable<string> items)
    {
        var a = items.Distinct(StringComparer.Ordinal).ToArray();
        if (a.Length == 0) return Empty;
        Array.Sort(a, StringComparer.Ordinal);
        return new(a);
    }

    public bool IsEmpty => Items.Count == 0;
    public bool Contains(string item) => Items.Contains(item);
    public TagSet Union(TagSet other) => other.IsEmpty ? this : IsEmpty ? other : Of(Items.Concat(other.Items));
    public TagSet Without(params string[] items) => Items.Any(items.Contains) ? Of(Items.Where(i => !items.Contains(i))) : this;
    public TagSet Except(TagSet other) => other.IsEmpty || IsEmpty ? this : Of(Items.Where(i => !other.Contains(i)));
    public bool Equals(TagSet? other) => other != null && key == other.key;
    public override bool Equals(object? obj) => Equals(obj as TagSet);
    public override int GetHashCode() => key.GetHashCode();
}

/// <summary>
/// A title split into its body and the marks of a version, for example "Song (Live) [Remastered]" → Song + {live, remaster}.
/// </summary>
public sealed partial class TitleFingerprint
{
    public sealed record RomanKeyed(string Key, bool IsJapanese);

    public string Core { get; }
    public TagSet Versions { get; }
    /// <summary>Everything written in brackets except guests. Two remixes are not one and the same remix.</summary>
    public TagSet Details { get; }
    /// <summary>
    /// The part of <see cref="Details"/> that may stand for another recording. Guests, "From …" and "Bonus Track" do not,
    /// nor does what <see cref="Versions"/> already compares. Example: "Song [PROGRESS]".
    /// </summary>
    public TagSet Qualifiers { get; }
    /// <summary>Guests named in the title, for example "(feat. DaBaby)".</summary>
    public TagSet Guests { get; }
    /// <summary>
    /// Classical titles often carry the name of the work, "Symphony No. 8 in G Major, Op. 88: IV. Allegro ma non troppo",
    /// where the other side only says "4. Allegro ma non troppo". This is what follows the colon, without its number.
    /// </summary>
    public string? Movement { get; }
    /// <summary>The romanised Japanese title, or a Latin title in the same spelling, so that 夏灯篭 meets Natsutourou.</summary>
    public RomanKeyed? Romanized { get; }

    private const RegexOptions O = RegexOptions.CultureInvariant;
    [GeneratedRegex(@"\s[-–—~]\s.+$", O)] private static partial Regex DashSuffix();
    [GeneratedRegex(@"^\d{1,3}\s*[.．、]\s*", O)] private static partial Regex LeadingNumber();
    [GeneratedRegex(@"(^|\s)(feat|ft|featuring|with)[\.\s]", O)] private static partial Regex Feature();
    [GeneratedRegex(@"\s(feat|ft|featuring)[\.\s].+$", O)] private static partial Regex FeatureSuffix();
    // "ver" has to be a word: "(Overflowing)" and "(Forever)" merely contain the letters.
    [GeneratedRegex(@"((?<![a-z])ver(?![a-z])|(?<![a-z])version|版)", O)] private static partial Regex VersionMark();
    // Says where the song was used, not which version it is.
    [GeneratedRegex(@"《|插曲|主题曲|片尾曲|片头曲|主题歌|挿入歌", O)] private static partial Regex Annotation();
    // Names the origin or the arranger; the recording is the same.
    [GeneratedRegex(@"《|插曲|主题曲|片尾曲|片头曲|主题歌|挿入歌|\bfrom\b|\bbonus\b|\bsoundtrack\b|\bost\b|\bexplicit\b|\bclean\b|\balbum ver|\barr\b", O)] private static partial Regex Note();
    [GeneratedRegex(@"^\s*(?:[ivx]{1,5}|\d{1,2})\s*[.．]\s*", O)] private static partial Regex MovementNumber();
    [GeneratedRegex(@"~tsu\s*([a-z])", O)] private static partial Regex Sokuon();
    private const int MinimumMovementLength = 4, MinimumRomanizedLength = 4;

    // Compared after SearchText.Normalize, hence simplified characters and katakana.
    private static readonly (string Tag, Regex Pattern)[] VersionWords = new (string, string)[]
    {
        ("live", @"\blive\b|现场|ライブ|演唱会"),
        ("acoustic", @"acoustic|\bunplugged\b|不插电|アコースティック"),
        ("remix", @"\bremix\b|\brmx\b|\bmix\b"),
        ("instrumental", @"instrumental|\binst\b|off vocal|伴奏|カラオケ|karaoke"),
        ("remaster", @"remaster"),
        ("demo", @"\bdemo\b"),
        ("edit", @"\bedit\b"),
        ("mono", @"\bmono\b"),
        // Played again by the same artist: often within a second or two, on another album.
        ("session", @"\bsessions?\b"),
        ("firsttake", @"\bthe first take\b"),
        ("orchestral", @"\borchestral\b|オーケストラ\s?アレンジ|管弦乐版"),
        ("reloaded", @"\breloaded\b"),
        ("acappella", @"\ba\s?cap?pella\b|アカペラ|清唱"),
        ("extended", @"\bextended\b"),
        ("rerecorded", @"\bre-?recorded\b|重录|新录"),
        ("cover", @"\bcover(ed)?\b|翻唱"),
        ("tempo", @"\bslowed\b|\breverb\b|\bsped\b|\bspeed\s?up\b|\bnightcore\b|\blo-?fi\b|\b8d\b"),
    }.Select(w => (w.Item1, new Regex(w.Item2, O | RegexOptions.Compiled))).ToArray();

    private static readonly ConcurrentDictionary<string, TitleFingerprint> Cache = new(StringComparer.Ordinal);

    public static TitleFingerprint Of(string title)
    {
        if (Cache.TryGetValue(title, out var known)) return known;
        if (Cache.Count > 60_000) Cache.Clear();
        return Cache[title] = new(title, true);
    }

    /// <summary>Version marks in any text, such as the album name "Dusk Till Dawn (Radio Edit)".</summary>
    public static TagSet VersionTags(string text)
    {
        var n = SearchText.Normalize(text);
        return TagSet.Of(VersionWords.Where(w => w.Pattern.IsMatch(n)).Select(w => w.Tag));
    }

    private TitleFingerprint(string title, bool findsMovement)
    {
        var normalized = LeadingNumber().Replace(SearchText.Normalize(RepairedFileName(title)), "");
        var versions = VersionWords.Where(w => w.Pattern.IsMatch(normalized)).Select(w => w.Tag).ToHashSet();
        var body = normalized;
        var removable = OuterSegments(body);
        removable.AddRange(DashSuffix().Matches(body).Select(m => m.Value));
        removable.AddRange(FeatureSuffix().Matches(body).Select(m => m.Value));
        List<string> details = [], qualifiers = [], guests = [];
        foreach (var segment in removable)
        {
            var isFeature = Feature().IsMatch(TrimEdges(segment));
            if (!isFeature && versions.Count == 0 && VersionMark().IsMatch(segment) && !Annotation().IsMatch(segment))
                versions.Add("ver:" + Compact(segment.Replace("version", "ver")));   // "Orchestra Ver." is "Orchestra Version"
            if (isFeature) guests.AddRange(TrackMatcher.ArtistSet(Feature().Replace(TrimEdges(segment), " ")).Where(n => n[0] != '~'));
            else
            {
                details.Add(Compact(segment));
                if (!VersionMark().IsMatch(segment) && !Note().IsMatch(segment) && !VersionWords.Any(w => w.Pattern.IsMatch(segment))) qualifiers.Add(Compact(segment));
            }
            body = body.Replace(segment, " ");
        }

        var core = Compact(body);
        Core = core.Length == 0 ? Compact(normalized) : core;
        Versions = TagSet.Of(versions);
        Details = TagSet.Of(details);
        Qualifiers = TagSet.Of(qualifiers.Where(q => q.Length > 0));
        Guests = TagSet.Of(guests);
        Romanized = Romanize(title, core.Length > 0, Core);

        // Only the last part: the names of the work before it differ far too much.
        var colon = findsMovement ? normalized.LastIndexOf(": ", StringComparison.Ordinal) : -1;
        if (colon < 0) return;
        var key = new TitleFingerprint(MovementNumber().Replace(normalized[(colon + 2)..], ""), false).Core;
        if (key.Length >= MinimumMovementLength && key != Core) Movement = key;
    }

    // MARK: Romanisation

    /// <summary>Gives the kana reading of Japanese text. Windows has one built in; without it only kana can be read.</summary>
    public static Func<string, string?>? JapaneseReader { get; set; }
    private static readonly ConcurrentDictionary<string, string> Readings = new(StringComparer.Ordinal);

    /// <summary>Clears what was computed before the reader was available.</summary>
    public static void ResetReadings() { Readings.Clear(); Cache.Clear(); }

    private static bool IsJapanese(char c) => c is (>= '\u3040' and <= '\u30FF') or (>= '\u31F0' and <= '\u31FF') or (>= '\u4E00' and <= '\u9FFF') or (>= '\u3400' and <= '\u4DBF');

    private static RomanKeyed? Romanize(string title, bool hasBody, string core)
    {
        if (core.Any(IsJapanese))
        {
            // A dictionary knows 時間 and 満ちてゆく, not the simplified characters and katakana that titles are compared in.
            var text = LeadingNumber().Replace(title.Normalize(NormalizationForm.FormKC).ToLowerInvariant(), "");
            if (hasBody)
            {
                foreach (var s in OuterSegments(text)) text = text.Replace(s, " ");
                text = FeatureSuffix().Replace(DashSuffix().Replace(text, ""), "");
            }
            var key = RomanKey(JapaneseReading(text.Trim()));
            return key.Length >= MinimumRomanizedLength ? new(key, true) : null;
        }
        if (!Ascii.IsValid(core) || !core.Any(char.IsAsciiLetter)) return null;
        var latin = RomanKey(core);
        return latin.Length >= MinimumRomanizedLength ? new(latin, false) : null;
    }

    private static string JapaneseReading(string text) => Readings.GetOrAdd(text, static t => Kana.ToRomaji(JapaneseReader?.Invoke(t) ?? t));

    /// <summary>Names in kana or Latin letters in one spelling (むト and Muto). Readings of kanji are not reliable enough for names.</summary>
    public static string RomanizedName(string name)
    {
        if (!name.All(c => c < 0x80 || c is >= '\u3040' and <= '\u30FF')) return name;
        return RomanKey(Ascii.IsValid(name) ? name : Kana.ToRomaji(name));
    }

    /// <summary>Long vowels are written in many ways (tourou, tōrō, toro); all become the same.</summary>
    public static string RomanKey(string text)
    {
        var key = Compact(Sokuon().Replace(SearchText.Normalize(text), "$1$1"));
        return key.Replace("ou", "o").Replace("oo", "o").Replace("uu", "u");
    }

    // MARK: Pieces

    private const string Openers = "([（【〔<《「『", Closers = ")]）】〕>》」』";

    private static List<string> OuterSegments(string text)
    {
        var list = new List<string>();
        int depth = 0, start = 0;
        for (var i = 0; i < text.Length; i++)
        {
            if (Openers.Contains(text[i])) { if (depth++ == 0) start = i; }
            else if (depth > 0 && Closers.Contains(text[i]) && --depth == 0) list.Add(text[start..(i + 1)]);
        }
        return list;
    }

    /// <summary>Untagged files whose name had blanks and brackets replaced by hyphens, "Til-We-Die--Feat--Vian-Izak-".</summary>
    public static string RepairedFileName(string title)
    {
        if (title.Any(char.IsWhiteSpace) || title.Count(c => c == '-') < 2) return title;
        var parts = title.Split("--");
        var main = parts[0].Replace('-', ' ').Trim();
        var rest = string.Join(' ', parts.Skip(1)).Replace('-', ' ').Trim();
        return main.Length == 0 ? title : rest.Length == 0 ? main : $"{main} ({rest})";
    }

    public static string Compact(string text)
    {
        var sb = new StringBuilder(text.Length);
        foreach (var r in text.EnumerateRunes())
        {
            if (r.IsAscii ? char.IsAsciiLetterOrDigit((char)r.Value) : Rune.GetUnicodeCategory(r) is <= UnicodeCategory.OtherNumber) sb.Append(r.ToString());
        }
        return sb.ToString();
    }

    private static string TrimEdges(string s)
    {
        static bool Edge(char c) => char.IsWhiteSpace(c) || char.IsPunctuation(c) || char.IsSymbol(c);
        int a = 0, b = s.Length;
        while (a < b && Edge(s[a])) a++;
        while (b > a && Edge(s[b - 1])) b--;
        return s[a..b];
    }
}

public static class Kana
{
    private static readonly Dictionary<string, string> Table = Build();

    private static Dictionary<string, string> Build()
    {
        const string rows = """
            ア a イ i ウ u エ e オ o カ ka キ ki ク ku ケ ke コ ko サ sa シ shi ス su セ se ソ so タ ta チ chi ツ tsu テ te ト to
            ナ na ニ ni ヌ nu ネ ne ノ no ハ ha ヒ hi フ fu ヘ he ホ ho マ ma ミ mi ム mu メ me モ mo ヤ ya ユ yu ヨ yo
            ラ ra リ ri ル ru レ re ロ ro ワ wa ヰ i ヱ e ヲ o ン n ガ ga ギ gi グ gu ゲ ge ゴ go ザ za ジ ji ズ zu ゼ ze ゾ zo
            ダ da ヂ ji ヅ zu デ de ド do バ ba ビ bi ブ bu ベ be ボ bo パ pa ピ pi プ pu ペ pe ポ po ヴ vu
            キャ kya キュ kyu キョ kyo シャ sha シュ shu ショ sho チャ cha チュ chu チョ cho ニャ nya ニュ nyu ニョ nyo ヒャ hya ヒュ hyu ヒョ hyo
            ミャ mya ミュ myu ミョ myo リャ rya リュ ryu リョ ryo ギャ gya ギュ gyu ギョ gyo ジャ ja ジュ ju ジョ jo ビャ bya ビュ byu ビョ byo
            ピャ pya ピュ pyu ピョ pyo ファ fa フィ fi フェ fe フォ fo ティ ti ディ di トゥ tu ドゥ du デュ dyu ウィ wi ウェ we ウォ wo
            ヴァ va ヴィ vi ヴェ ve ヴォ vo シェ she ジェ je チェ che ツァ tsa ツェ tse ツォ tso
            ァ a ィ i ゥ u ェ e ォ o ャ ya ュ yu ョ yo ヮ wa ヵ ka ヶ ke
            """;
        var parts = rows.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        var d = new Dictionary<string, string>();
        for (var i = 0; i + 1 < parts.Length; i += 2) d[parts[i]] = parts[i + 1];
        return d;
    }

    public static string ToRomaji(string text)
    {
        var s = string.Create(text.Length, text, static (span, src) => { for (var i = 0; i < src.Length; i++) span[i] = src[i] is >= 'ぁ' and <= 'ゖ' ? (char)(src[i] + 0x60) : src[i]; });
        var sb = new StringBuilder();
        var doubled = false;
        for (var i = 0; i < s.Length; i++)
        {
            if (s[i] == 'ッ') { doubled = true; continue; }
            if (s[i] == 'ー') { if (sb.Length > 0 && "aeiou".Contains(sb[^1])) sb.Append(sb[^1]); continue; }
            string? roman = null;
            if (i + 1 < s.Length && Table.TryGetValue(s.Substring(i, 2), out roman)) i++;
            else if (!Table.TryGetValue(s[i].ToString(), out roman)) { sb.Append(s[i]); doubled = false; continue; }
            if (doubled) sb.Append(roman[0] == 'c' ? 't' : roman[0]);
            doubled = false;
            sb.Append(roman);
        }
        return sb.ToString();
    }
}
