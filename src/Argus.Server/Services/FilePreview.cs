using Microsoft.AspNetCore.StaticFiles;

namespace Argus.Server.Services;

/// <summary>
/// The content type a host file is served with for the Explorer preview.
///
/// Text-like files (source, markdown, logs, config, HTML) all go out as text/plain: the preview
/// shows their source, and HTML served as HTML from this origin would be a page running next to
/// the session cookie.
/// </summary>
public static class FilePreview
{
    private static readonly FileExtensionContentTypeProvider Known = new();

    private static readonly HashSet<string> Text = new(StringComparer.OrdinalIgnoreCase)
    {
        ".txt", ".md", ".markdown", ".log", ".json", ".jsonl", ".csv", ".tsv", ".xml", ".yml", ".yaml",
        ".toml", ".ini", ".cfg", ".conf", ".env", ".srt", ".vtt", ".html", ".htm", ".css", ".scss",
        ".js", ".mjs", ".cjs", ".ts", ".tsx", ".jsx", ".py", ".cs", ".csproj", ".sln", ".slnx", ".ps1",
        ".psm1", ".sh", ".bat", ".cmd", ".java", ".kt", ".go", ".rs", ".c", ".h", ".cpp", ".hpp",
        ".sql", ".gitignore", ".gitattributes", ".editorconfig", ".props", ".targets", ".lock",
    };

    private static readonly Dictionary<string, string> Extra = new(StringComparer.OrdinalIgnoreCase)
    {
        [".mkv"] = "video/x-matroska",
        [".mov"] = "video/mp4",
        [".m4v"] = "video/mp4",
        [".webm"] = "video/webm",
        [".m4a"] = "audio/mp4",
        [".flac"] = "audio/flac",
        [".opus"] = "audio/ogg",
        [".avif"] = "image/avif",
        [".webp"] = "image/webp",
    };

    public static string ContentType(string path)
    {
        string ext = Path.GetExtension(path);
        if (Text.Contains(ext)) return "text/plain; charset=utf-8";
        if (Extra.TryGetValue(ext, out var extra)) return extra;
        return Known.TryGetContentType(path, out var type) ? type : "application/octet-stream";
    }
}
