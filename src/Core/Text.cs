using System.Globalization;
using System.Text;

namespace LosslessCompanion;

/// <summary>Search and matching ignore case, accents and width; traditional equals simplified, hiragana equals katakana.</summary>
public static class SearchText
{
    private static readonly char[] Simplified = LoadTable();

    private static char[] LoadTable()
    {
        var map = new char[0x10000];
        for (var i = 0; i < map.Length; i++) map[i] = (char)i;
        using var s = typeof(SearchText).Assembly.GetManifestResourceStream("hant-hans.txt")!;
        var text = new StreamReader(s, Encoding.UTF8).ReadToEnd();
        for (var i = 0; i + 1 < text.Length; i += 2) map[text[i]] = text[i + 1];
        for (var c = 'ぁ'; c <= 'ゖ'; c++) map[c] = (char)(c + 0x60);
        return map;
    }

    public static string Normalize(string? text)
    {
        if (string.IsNullOrEmpty(text)) return "";
        var ascii = true;
        foreach (var c in text) if (c > 0x7F) { ascii = false; break; }
        if (ascii) return text.ToLowerInvariant();
        var d = text.Normalize(NormalizationForm.FormKD);
        var sb = new StringBuilder(d.Length);
        foreach (var c in d)
        {
            // The voicing marks of kana are letters in their own right, not accents.
            if (c is '\u3099' or '\u309A') { sb.Append(c); continue; }
            if (CharUnicodeInfo.GetUnicodeCategory(c) == UnicodeCategory.NonSpacingMark) continue;
            sb.Append(c);
        }
        var folded = sb.ToString().Normalize(NormalizationForm.FormC).ToLowerInvariant();
        return string.Create(folded.Length, folded, static (span, src) =>
        {
            for (var i = 0; i < src.Length; i++) span[i] = Simplified[src[i]];
        });
    }

    public static string ToSimplified(string text) => string.Create(text.Length, text, static (span, src) =>
    {
        for (var i = 0; i < src.Length; i++) span[i] = src[i] is >= 'ぁ' and <= 'ゖ' ? src[i] : Simplified[src[i]];
    });

    public static string[] Tokens(string query) => Normalize(query).Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
}

/// <summary>Order as people expect it: numbers by value, case and width ignored.</summary>
public sealed class NaturalOrder : IComparer<string>
{
    public static readonly NaturalOrder Shared = new();
    private readonly CompareInfo info = CultureInfo.GetCultureInfo("zh-TW").CompareInfo;
    private const CompareOptions Options = CompareOptions.IgnoreCase | CompareOptions.IgnoreWidth | CompareOptions.IgnoreKanaType | CompareOptions.NumericOrdering;

    public int Compare(string? a, string? b)
    {
        var r = info.Compare(a, b, Options);
        return r != 0 ? r : string.CompareOrdinal(a, b);
    }

    /// <summary>For sorting thousands of rows: comparing keys is much cheaper than comparing strings.</summary>
    public SortKey Key(string? s) => info.GetSortKey(s ?? "", Options);
}

public static class Format
{
    public static string Time(double seconds)
    {
        if (double.IsNaN(seconds) || seconds < 0) seconds = 0;
        var s = (long)seconds;
        return s >= 3600 ? $"{s / 3600}:{s / 60 % 60:00}:{s % 60:00}" : $"{s / 60}:{s % 60:00}";
    }

    public static string SampleRate(double hz) => (hz / 1000).ToString("0.###", CultureInfo.InvariantCulture) + " kHz";
    public static string SampleRates(IEnumerable<int> rates) => string.Join("/", rates.Select(r => (r / 1000.0).ToString("0.###", CultureInfo.InvariantCulture))) + " kHz";
    public static string Spec(double hz, int bits) => bits > 0 ? $"{SampleRate(hz)} / {bits}-bit" : SampleRate(hz);
    public static bool IsHiRes(int rate, int bits) => rate > 48000 || bits > 24;
    public static string Count(int n) => n.ToString("N0", CultureInfo.InvariantCulture);

    public static string LongDuration(double seconds)
    {
        var minutes = (long)seconds / 60;
        return minutes >= 60 ? L.T("{0} 小時 {1} 分鐘", minutes / 60, minutes % 60) : L.T("{0} 分鐘", minutes);
    }
}

/// <summary>Traditional Chinese is the source language; English comes from the Mac app's string catalogue.</summary>
public static class L
{
    private static readonly Dictionary<string, string> English = Load();
    public static bool IsEnglish { get; set; }

    private static Dictionary<string, string> Load()
    {
        using var s = typeof(L).Assembly.GetManifestResourceStream("en.json")!;
        var d = System.Text.Json.JsonSerializer.Deserialize<Dictionary<string, string>>(s)!;
        using var own = typeof(L).Assembly.GetManifestResourceStream("en-windows.json")!;
        foreach (var (k, v) in System.Text.Json.JsonSerializer.Deserialize<Dictionary<string, string>>(own)!) d[k] = v;
        return d;
    }

    public static string T(string zh) => IsEnglish && English.TryGetValue(zh, out var en) ? en : zh;
    /// <summary>English texts say {0#~ song|~ songs} where the number decides the word.</summary>
    public static string T(string zh, params object[] args) => string.Format(CultureInfo.InvariantCulture,
        Plural.Replace(T(zh), m => { var n = args[int.Parse(m.Groups[1].Value)].ToString()!; return (n == "1" ? m.Groups[2] : m.Groups[3]).Value.Replace("~", n); }), args);
    private static readonly System.Text.RegularExpressions.Regex Plural = new(@"\{(\d+)#([^|}]*)\|([^}]*)\}");
    public static string Hint(string name, string keys) => IsEnglish ? $"{name} ({keys})" : $"{name}（{keys}）";
    public static string Comma => IsEnglish ? ", " : "，";
    /// <summary>The name of a column: one artist, where the pages say artists.</summary>
    public static string Field(string zh) => IsEnglish && English.TryGetValue("field." + zh, out var en) ? en : T(zh);
    public static bool HasEnglish(string zh) => English.ContainsKey(zh);
}
