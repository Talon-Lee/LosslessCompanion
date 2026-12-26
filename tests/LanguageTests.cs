using System.Text.RegularExpressions;

namespace LosslessCompanion.Tests;

public class LanguageTests
{
    /// <summary>Every text that the app asks for by name has an English version, with the same places for values.</summary>
    [Fact]
    public void EveryTextHasEnglish()
    {
        var root = AppContext.BaseDirectory;
        while (!Directory.Exists(Path.Combine(root, "src", "App"))) root = Path.GetDirectoryName(root)!;
        var missing = new List<string>();
        foreach (var file in Directory.EnumerateFiles(Path.Combine(root, "src"), "*.cs", SearchOption.AllDirectories).Where(f => !f.Contains(Path.DirectorySeparatorChar + "obj" + Path.DirectorySeparatorChar)))
            foreach (Match m in Regex.Matches(File.ReadAllText(file), "L\\.T\\(\"((?:[^\"\\\\]|\\\\.)*)\""))
            {
                var key = m.Groups[1].Value;
                if (Regex.IsMatch(key, "[\\u3400-\\u9fff]") && !L.HasEnglish(key)) missing.Add($"{Path.GetFileName(file)}: {key}");
            }
        Assert.Empty(missing);
    }

    [Fact]
    public void EnglishCountsAgree()
    {
        var before = L.IsEnglish;
        L.IsEnglish = true;
        try
        {
            Assert.Equal("1 song, 3 min", L.T("{0} 首歌曲，{1}", 1, "3 min"));
            Assert.Equal("1,204 songs, 3 min", L.T("{0} 首歌曲，{1}", "1,204", "3 min"));
            Assert.Equal("Artist", L.Field("歌手"));
        }
        finally { L.IsEnglish = before; }
    }
}
