using Argus.Server.Services;

namespace Argus.Server.Api;

public sealed record OpenWithRequest(string Path, string? App);

public sealed record FolderFavouriteRequest(string Path, string? Name);

/// <summary>
/// The host's filesystem, and handing one of its files to an app over there.
///
/// Plain HTTP for the same reason as <see cref="WindowEndpoints"/>: nothing here needs a live
/// connection, and a directory listing on a slow drive has no business sharing a queue with
/// keystrokes.
/// </summary>
public static class ExplorerEndpoints
{
    public static void MapExplorerEndpoints(this WebApplication app)
    {
        // One directory of the host filesystem, for the Browse dialog. A file picker in the browser
        // would list the phone's files and hand back no path at all, so the listing has to come
        // from the machine being controlled.
        app.MapGet("/api/browse", (string? path) =>
            Results.Ok(Listing(HostFileBrowser.List(path, runnableOnly: true))));

        // The Explorer page's listing - every file, not just the launchable ones.
        app.MapGet("/api/explore", (string? path) =>
            Results.Ok(Listing(HostFileBrowser.List(path, runnableOnly: false))));

        // One host file's bytes, for the Explorer page's preview: video, audio, images, PDFs and
        // text are shown in the browser instead of on the PC. Range requests are honoured so a
        // video can seek without downloading the whole file first.
        app.MapGet("/api/file", (string? path, bool? download, HttpContext context) =>
        {
            if (string.IsNullOrWhiteSpace(path)) return Results.BadRequest(new { error = "No path" });

            string full;
            try { full = Path.GetFullPath(path.Trim()); }
            catch (Exception ex) { return Results.BadRequest(new { error = ex.Message }); }

            if (!File.Exists(full)) return Results.NotFound(new { error = $"'{full}' is not a file." });

            // The file is served from this origin, which holds the session cookie. A host .html or
            // .svg must not run script here, so every response is sandboxed and never sniffed.
            // PDFs are the exception: a sandboxed response is refused by the browser's PDF viewer,
            // which runs isolated from the page anyway.
            string contentType = FilePreview.ContentType(full);
            if (contentType != "application/pdf")
            {
                context.Response.Headers["Content-Security-Policy"] = "sandbox; default-src 'none'; img-src 'self' data:; media-src 'self'; style-src 'unsafe-inline'";
            }
            context.Response.Headers["X-Content-Type-Options"] = "nosniff";
            context.Response.Headers.CacheControl = "no-store";

            return Results.File(
                full,
                contentType,
                fileDownloadName: download == true ? Path.GetFileName(full) : null,
                enableRangeProcessing: true);
        });

        // Favourite folders, pinned to the top of the Explorer page. Each change answers with the
        // whole list so every client sees the same order.
        app.MapGet("/api/explore/favourites", (FolderFavouriteStore store) => Results.Ok(store.Current));

        app.MapPut("/api/explore/favourites", (FolderFavouriteRequest body, FolderFavouriteStore store) =>
            Results.Ok(store.Add(body.Path, body.Name)));

        app.MapDelete("/api/explore/favourites", (string path, FolderFavouriteStore store) =>
            Results.Ok(store.Remove(path)));

        // The apps the Explorer page offers, so the list lives in one place.
        app.MapGet("/api/open-with/apps", () => Results.Ok(OpenWithLauncher.Apps.Select(a => new
        {
            key = a.Key,
            label = a.Label,
            handlesFolders = a.HandlesFolders,
            handlesFiles = a.HandlesFiles,
        })));

        // Opens a file or folder on the host, in a named app or its default one.
        app.MapPost("/api/open-with", (OpenWithRequest body, OpenWithLauncher launcher) =>
        {
            var result = launcher.Open(body.Path, body.App);
            return Results.Ok(new { started = result.Started, reason = result.Reason });
        });
    }

    private static object Listing(BrowseListing listing) => new
    {
        path = listing.Path,
        label = listing.Label,
        parent = listing.Parent,
        error = listing.Error,
        entries = listing.Entries.Select(e => new
        {
            name = e.Name,
            path = e.Path,
            isDirectory = e.IsDirectory,
        }),
    };
}
