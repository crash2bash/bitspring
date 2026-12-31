using System.Text.Json;

namespace BitSpring.Model;

// The commands of the playlists, the quality check, the rip check, the blind test, the streaming
// services, the network's media servers and shares, and the stars (api.ts's names, as PlayerApi.cs
// has the rest).
public sealed partial class PlayerApi
{
    // MARK: Stars

    /// <summary>The stars on <paramref name="path"/>, 0 to 5 (0: none). Answers with the marks' new <c>rev</c>.</summary>
    public Task<long> MarkRatingAsync(string path, int rating) =>
        Ask("mark_rating", Args(w =>
        {
            w.WriteString("path", path);
            w.WriteNumber("rating", rating);
        }), Json.Int64);

    // MARK: Playlists

    public Task<List<PlaylistSummary>> PlaylistsAsync() => Need("playlists_list", null, Json.ListPlaylistSummary);

    public Task<PlaylistDetail> PlaylistAsync(string id) => Need("playlist_get", Args(w => w.WriteString("id", id)), Json.PlaylistDetail);

    public Task<PlaylistSummary> PlaylistCreateAsync(string name, IReadOnlyList<PlaylistEntry> entries, SmartRules? smart = null) =>
        Need("playlist_create", Args(w =>
        {
            w.WriteString("name", name);
            WriteEntries(w, entries);
            WriteSmart(w, smart);
        }), Json.PlaylistSummary);

    /// <summary>A new name, new entries (null: as they are), or a smart playlist's new rules.</summary>
    public Task<PlaylistSummary> PlaylistUpdateAsync(string id, string? name = null, IReadOnlyList<PlaylistEntry>? entries = null, SmartRules? smart = null) =>
        Need("playlist_update", Args(w =>
        {
            w.WriteString("id", id);
            WriteString(w, "name", name);
            if (entries is null)
            {
                w.WriteNull("entries");
            }
            else
            {
                WriteEntries(w, entries);
            }
            WriteSmart(w, smart);
        }), Json.PlaylistSummary);

    /// <summary>Adds what the playlist doesn't hold yet (a track is in a playlist once).</summary>
    public Task<PlaylistSummary> PlaylistAddAsync(string id, IReadOnlyList<PlaylistEntry> entries) =>
        Need("playlist_add", Args(w =>
        {
            w.WriteString("id", id);
            WriteEntries(w, entries);
        }), Json.PlaylistSummary);

    /// <summary>Ids of the playlists that hold this file or stream (not smart ones).</summary>
    public Task<List<string>> PlaylistsWithAsync(string uri) => Need("playlists_with", Args(w => w.WriteString("uri", uri)), Json.ListString);

    public Task<PlaylistSummary> PlaylistRemoveUriAsync(string id, string uri) =>
        Need("playlist_remove_uri", Args(w =>
        {
            w.WriteString("id", id);
            w.WriteString("uri", uri);
        }), Json.PlaylistSummary);

    public Task PlaylistDeleteAsync(string id) => Run("playlist_delete", Args(w => w.WriteString("id", id)));

    public Task<List<Imported>> PlaylistImportFileAsync(string path) =>
        Need("playlist_import_file", Args(w => w.WriteString("path", path)), Json.ListImported);

    public Task<List<Imported>> PlaylistImportTextAsync(string text, string name) =>
        Need("playlist_import_text", Args(w =>
        {
            w.WriteString("text", text);
            w.WriteString("name", name);
        }), Json.ListImported);

    /// <summary>Writes the playlist to <paramref name="path"/> (its extension says the format); answers where it went.</summary>
    public Task<string> PlaylistExportAsync(string id, string? path, PlaylistFormat? format = null) =>
        Need("playlist_export", Args(w =>
        {
            w.WriteString("id", id);
            WriteString(w, "path", path);
            WriteString(w, "format", format?.Name());
        }), Json.String);

    private static void WriteEntries(Utf8JsonWriter w, IReadOnlyList<PlaylistEntry> entries)
    {
        w.WritePropertyName("entries");
        JsonSerializer.Serialize(w, entries.ToList(), Json.ListPlaylistEntry);
    }

    private static void WriteSmart(Utf8JsonWriter w, SmartRules? smart)
    {
        w.WritePropertyName("smart");
        if (smart is null)
        {
            w.WriteNullValue();
        }
        else
        {
            JsonSerializer.Serialize(w, smart, Json.SmartRules);
        }
    }

    // MARK: The quality check

    /// <summary>Earlier checks of these files, if the files are as they were (null for the others).</summary>
    public async Task<IReadOnlyList<QualityReport?>> QualityCachedAsync(IReadOnlyList<string> paths) =>
        await Need("quality_cached", Args(w => WriteStrings(w, "paths", paths)), Json.ListQualityReport).ConfigureAwait(false);

    /// <summary>Checks one file (reads it whole: seconds).</summary>
    public Task<QualityReport> QualityCheckAsync(string path) => Need("quality_check", Args(w => w.WriteString("path", path)), Json.QualityReport);

    // MARK: The rip check

    /// <summary>What an earlier check of this album came to (its tracks' files, in disc order), if the files are as they were; null: never checked.</summary>
    public Task<RipResult?> RipCachedAsync(IReadOnlyList<string> paths) => Ask("rip_cached", Args(w => WriteStrings(w, "paths", paths)), Json.RipResult);

    /// <summary>The tracks read by the check that runs now, of how many; null: none is reading.</summary>
    public async Task<(int Done, int Total)?> RipProgressAsync() =>
        await Ask("rip_progress", null, Json.ListInt64).ConfigureAwait(false) is [long done, long total] ? ((int)done, (int)total) : null;

    /// <summary>
    /// Compares the album with other people's rips of the same CD: reads all of it, then asks the
    /// CUETools database once (the lengths of the disc's tracks are all that is sent).
    /// </summary>
    public Task<RipResult> RipCheckAsync(IReadOnlyList<string> paths) => Need("rip_check", Args(w => WriteStrings(w, "paths", paths)), Json.RipResult);

    // MARK: The blind test

    /// <summary>
    /// Prepares a blind test and starts playing A (takes a while: both sides are decoded).
    /// <paramref name="generation"/>: the player's start number as the test took the player
    /// (<see cref="PlayerStore.PlayGeneration"/>): a track still opening doesn't begin over it.
    /// </summary>
    public Task<AbxInfo> AbxStartAsync(AbxKind kind, string a, string? b, string deviceUid, bool exclusive, int trials, int? generation = null) =>
        Need("abx_start", Args(w =>
        {
            w.WriteString("kind", kind.Name());
            w.WriteString("a", a);
            WriteString(w, "b", b);
            w.WriteString("deviceUid", deviceUid);
            w.WriteBoolean("exclusive", exclusive);
            w.WriteNumber("trials", trials);
            WriteNumber(w, "generation", generation);
        }), Json.AbxInfo);

    public Task AbxListenAsync(AbxWhich which) => Run("abx_listen", Args(w => w.WriteString("which", which.Name())));

    public async Task<int> AbxSetTrialsAsync(int trials) =>
        (int)await Ask("abx_set_trials", Args(w => w.WriteNumber("trials", trials)), Json.Double).ConfigureAwait(false);

    /// <summary>"X is A" (or B). The result comes with the last answer.</summary>
    public Task<AbxProgress> AbxAnswerAsync(bool isA) => Need("abx_answer", Args(w => w.WriteBoolean("isA", isA)), Json.AbxProgress);

    public Task AbxAgainAsync() => Run("abx_again", null);

    public Task AbxStopAsync() => Run("abx_stop", null);

    // MARK: Streaming

    public Task<StreamingStatus> StreamingStatusAsync() => Need("streaming_status", null, Json.StreamingStatus);

    public Task StreamingSetQualityAsync(string quality) => Run("streaming_set_quality", Args(w => w.WriteString("quality", quality)));

    /// <summary>
    /// Signs in to <paramref name="service"/>: the core sends the <c>streaming-login</c> event with
    /// the service's page, which the app shows; this answers once the page has sent the core back
    /// its answer (<see cref="StreamingLoginResultAsync"/>), or was closed.
    /// </summary>
    public Task<List<StreamingAccount>> StreamingLoginAsync(string service) =>
        Need("streaming_login", Args(w => w.WriteString("service", service)), Json.ListStreamingAccount);

    /// <summary>The sign-in page's answer: the address it was sent back to (null: closed without signing in).</summary>
    public Task StreamingLoginResultAsync(string? url) => Run("streaming_login_result", Args(w => WriteString(w, "url", url)));

    public Task StreamingLogoutAsync(string service) => Run("streaming_logout", Args(w => w.WriteString("service", service)));

    public Task<StreamSearch> StreamingSearchAsync(string service, string query) =>
        Need("streaming_search", Args(w =>
        {
            w.WriteString("service", service);
            w.WriteString("query", query);
        }), Json.StreamSearch);

    public Task<StreamAlbumPage> StreamingAlbumAsync(string service, string id) =>
        Need("streaming_album", Args(w =>
        {
            w.WriteString("service", service);
            w.WriteString("id", id);
        }), Json.StreamAlbumPage);

    public Task<List<SAlbum>> StreamingFavoritesAsync(string service) =>
        Need("streaming_favorites", Args(w => w.WriteString("service", service)), Json.ListSAlbum);

    public Task<List<SPlaylist>> StreamingPlaylistsAsync(string service) =>
        Need("streaming_playlists", Args(w => w.WriteString("service", service)), Json.ListSPlaylist);

    public Task<StreamPlaylistPage> StreamingPlaylistAsync(string service, string id) =>
        Need("streaming_playlist", Args(w =>
        {
            w.WriteString("service", service);
            w.WriteString("id", id);
        }), Json.StreamPlaylistPage);

    public Task<Imported> StreamingImportPlaylistAsync(string service, string id) =>
        Need("streaming_import_playlist", Args(w =>
        {
            w.WriteString("service", service);
            w.WriteString("id", id);
        }), Json.Imported);

    /// <summary>The playlist's entries that can't play looked up on <paramref name="service"/>; how many were found.</summary>
    public async Task<int> StreamingFindMissingAsync(string playlistId, string service) =>
        (int)await Ask("streaming_find_missing", Args(w =>
        {
            w.WriteString("playlistId", playlistId);
            w.WriteString("service", service);
        }), Json.Double).ConfigureAwait(false);

    // MARK: The network (media servers, shared folders; every build has them)

    /// <summary>The servers known now (saved ones, and those found lately): no search, at once.</summary>
    public Task<List<NetServer>> NetworkServersAsync() => Need("network_servers", null, Json.ListNetServer);

    /// <summary>The servers after looking for them on the network (about 3 s).</summary>
    public Task<List<NetServer>> NetworkDiscoverAsync() => Need("network_discover", null, Json.ListNetServer);

    /// <summary>A folder's entries: folders and tracks (<paramref name="folder"/> null: the server's top).</summary>
    public Task<List<NetEntry>> NetworkBrowseAsync(string server, string? folder) =>
        Need("network_browse", Args(w =>
        {
            w.WriteString("server", server);
            WriteString(w, "folder", folder);
        }), Json.ListNetEntry);

    /// <summary>
    /// A computer's shared folders, checked with this account and saved (an empty
    /// <paramref name="user"/> is a guest). <paramref name="share"/>: for a computer that doesn't
    /// list its shares. Refused with <c>networkLogin</c> when the account isn't taken.
    /// </summary>
    public Task<NetServer> NetworkAddSmbAsync(string host, string user, string password, string? name, string? share) =>
        Need("network_add_smb", Args(w =>
        {
            w.WriteString("host", host);
            w.WriteString("user", user);
            w.WriteString("password", password);
            WriteString(w, "name", name);
            WriteString(w, "share", share);
        }), Json.NetServer);

    /// <summary>A saved server forgotten (a computer's password with it).</summary>
    public Task NetworkForgetAsync(string server) => Run("network_forget", Args(w => w.WriteString("server", server)));

    /// <summary>The picture an entry named (its <see cref="NetEntry.Art"/>), as a <c>data:</c> URL; null: none.</summary>
    public Task<string?> NetworkArtAsync(string url) => Ask("network_art", Args(w => w.WriteString("url", url)), Json.String);
}
