using System.Text.Json;
using System.Text.Json.Serialization;

namespace Argus.Server.Services;

/// <summary>One favourite folder of the Explorer page. Name defaults to the folder's own name.</summary>
public sealed record FolderFavourite(
    [property: JsonPropertyName("path")] string Path,
    [property: JsonPropertyName("name")] string Name);

/// <summary>
/// The folders pinned to the top of the Explorer page, in the order they were added.
///
/// Saved on the host, like <see cref="PortPreferenceStore"/>, so a favourite added from the laptop
/// is there on the phone too. Paths are compared case-insensitively, as Windows does.
/// </summary>
public sealed class FolderFavouriteStore
{
    private readonly string _path;
    private readonly ILogger<FolderFavouriteStore> _log;
    private readonly Lock _gate = new();
    private readonly List<FolderFavourite> _items;

    public FolderFavouriteStore(ILogger<FolderFavouriteStore> log, IConfiguration config)
    {
        _log = log;
        _path = config["Argus:FolderFavouritesPath"] ?? System.IO.Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Argus",
            "folders.json");
        _items = Load();
    }

    public IReadOnlyList<FolderFavourite> Current
    {
        get { lock (_gate) return [.. _items]; }
    }

    /// <summary>Adds a folder, or renames it if it is already there. Returns the list afterwards.</summary>
    public IReadOnlyList<FolderFavourite> Add(string path, string? name)
    {
        string full;
        try { full = Normalise(path); }
        catch (Exception ex) when (ex is ArgumentException or NotSupportedException or PathTooLongException) { return Current; }

        string label = string.IsNullOrWhiteSpace(name) ? DefaultName(full) : name.Trim();

        lock (_gate)
        {
            int at = IndexOf(full);
            if (at >= 0) _items[at] = _items[at] with { Name = label };
            else _items.Add(new FolderFavourite(full, label));
            Save();
            return [.. _items];
        }
    }

    public IReadOnlyList<FolderFavourite> Remove(string path)
    {
        lock (_gate)
        {
            int at = -1;
            try { at = IndexOf(Normalise(path)); } catch (Exception) { }
            if (at >= 0)
            {
                _items.RemoveAt(at);
                Save();
            }
            return [.. _items];
        }
    }

    private int IndexOf(string full) =>
        _items.FindIndex(f => string.Equals(f.Path, full, StringComparison.OrdinalIgnoreCase));

    /// <summary>Full path, without a trailing separator except at a drive root.</summary>
    private static string Normalise(string path)
    {
        if (string.IsNullOrWhiteSpace(path)) throw new ArgumentException("No path");
        string full = System.IO.Path.GetFullPath(path.Trim());
        string root = System.IO.Path.GetPathRoot(full) ?? string.Empty;
        return full.Length > root.Length ? full.TrimEnd('\\', '/') : full;
    }

    private static string DefaultName(string full)
    {
        string name = System.IO.Path.GetFileName(full);
        return name.Length > 0 ? name : full;
    }

    private List<FolderFavourite> Load()
    {
        try
        {
            if (!File.Exists(_path)) return [];
            var saved = JsonSerializer.Deserialize<List<FolderFavourite>>(File.ReadAllText(_path)) ?? [];
            return [.. saved.Where(f => !string.IsNullOrWhiteSpace(f.Path))
                .Select(f => f with { Name = string.IsNullOrWhiteSpace(f.Name) ? DefaultName(f.Path) : f.Name })];
        }
        catch (Exception ex) when (ex is IOException or JsonException or UnauthorizedAccessException)
        {
            _log.LogWarning(ex, "Could not read the folder favourites at {Path}; starting empty", _path);
            return [];
        }
    }

    private void Save()
    {
        try
        {
            Directory.CreateDirectory(System.IO.Path.GetDirectoryName(_path)!);
            File.WriteAllText(_path, JsonSerializer.Serialize(_items, new JsonSerializerOptions { WriteIndented = true }));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            _log.LogWarning(ex, "Could not persist the folder favourites to {Path}", _path);
        }
    }
}
