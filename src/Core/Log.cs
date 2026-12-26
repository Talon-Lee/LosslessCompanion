namespace LosslessCompanion;

/// <summary>A small file for looking into problems. It says what failed and how long things took, not what was played.</summary>
public static class Log
{
    private static readonly Lock Gate = new();
    private const long Limit = 512 * 1024;
    public static string FilePath => AppPaths.File("log.txt");

    public static void Write(string text)
    {
        try
        {
            lock (Gate)
            {
                Directory.CreateDirectory(AppPaths.Support);
                var file = new FileInfo(FilePath);
                if (file.Exists && file.Length > Limit) File.Move(FilePath, FilePath + ".old", true);
                File.AppendAllText(FilePath, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss.fff} {text}{Environment.NewLine}");
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    public static void Error(string where, Exception e) => Write($"{where}: {e}");
}
