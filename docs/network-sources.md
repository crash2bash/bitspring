# Network sources: DLNA media servers and SMB shares

Music on the network, browsed and played where it is. Nothing is added to the library: a
"Network" section lists media servers (UPnP/DLNA: MinimServer, Twonky, Serviio, Jellyfin, Plex,
a NAS's own server, …) and computers with shared folders (SMB: Windows file sharing, a NAS,
Samba, a Mac's File Sharing), and lets the listener walk their folders and play what is there.
Unlike Qobuz and TIDAL, this is in every build (store builds too).

The work is in Rust, shared by every app: `crates/engine/src/net/dlna.rs` (media servers),
`crates/engine/src/net/source.rs` (a file read over HTTP with Range requests), `crates/shares`
(SMB), and the commands in `apps/desktop/src-tauri/src/network.rs`.

## Playing

A network track's address is its "path", exactly as a library track's file path: it goes into
the queue (`set_queue`) and to `play_file` as any other path does.

- On a media server: the file's own `http://` URL (the server's original, never one of the
  copies it converts on the fly).
- On a share: `smb://host/share/folder/file.flac`, each part percent-encoded. The user name and
  password are not in it: the app keeps them per host.

FLAC, ALAC, WAV, AIFF, MP3, AAC, Ogg and Opus play as they arrive and seek by asking the server
for another part of the file; only a window of the decoded track is held in memory, as for a
local file. DSD (DSF, DFF), APE, WavPack, TTA and DTS are copied whole into the cache
first (`<cache>/network`, at most 4 GB, oldest first out; a file over 3 GB doesn't play), then
play as a local file does — DSD natively or as DoP where the DAC takes it. That first copy takes
a moment (a DSD128 track is a few hundred MB). A copy is used again while the server gives the
file's length and last change as they were when it was made (asked once a run); a file changed
on the server is copied anew. With the server out of reach, the copy there is plays; a sign-in
changed or a computer forgotten takes its copies with it. A media server that can't send part of a file
(no Range, or no length) gets the same: the file is copied first, then played from the copy. A file
the server won't send in parts at all (MiniDLNA answers 406 to a Range on its album art) is asked
for again whole. An SACD image (.iso) isn't listed on a share: its
tracks are the library's, once its folder is scanned. A media server's raw PCM copies
(audio/L16, L24) are left out. A CD rip hiding DTS in its PCM plays as the 5.1 it is, as it
does from a local file, and so does an AAC file's gapless edit list.

A playlist may hold network tracks (saved from a queue that had them): they count as there while
their server is one the listener has (saved, announced on the network, or browsed before), and
never otherwise — an imported playlist can't make the app fetch from anywhere else. An M3U, PLS
or XSPF exported with such tracks (their `smb://` and `http://` addresses as they are) brings
them back on import while their server is one the listener has — for a media server, at its own
address and port (the one it announced, or one its tracks were browsed at this run), not any
other port of that machine; a track on any other server is imported as not found, and that
server is never asked.

Tags: a media server's track carries the server's tags (title, artist, album, …) and its album
art; a file on a share carries its own tags, and its folder's cover.jpg / folder.jpg when it has
no picture inside.

## Commands

All are in every build. `NetServer`, `NetEntry` are camelCase JSON.

| Command | Arguments | Answer |
|---|---|---|
| `network_servers` | — | `NetServer[]`: saved servers and those found lately (no search, instant) |
| `network_discover` | — | `NetServer[]` after looking for servers on the network (about 3 s) |
| `network_browse` | `server: string`, `folder?: string` | `NetEntry[]`: a folder's entries (no `folder`: the server's top) |
| `network_add_smb` | `host`, `user`, `password`, `name?`, `share?` | `NetServer`: checked and saved (an empty `user` is a guest) |
| `network_forget` | `server: string` | — (a saved server and its password are forgotten; `writeFailed` if that couldn't be saved) |
| `network_art` | `url: string` | `string \| null`: a `data:` URL of a picture an entry named (null: it has none; an error: the server didn't answer, ask again later) |

```ts
type NetServer = {
  id: string;            // "dlna:<udn>" or "smb://<host>"
  kind: "dlna" | "smb";
  name: string;
  detail: string;        // the model ("Synology DS220+"), or the host's address
  saved: boolean;        // kept between runs (SMB added by hand; a media server browsed before)
  online: boolean;       // seen on the network now (a saved media server may not be)
};

type NetEntry = {
  kind: "folder" | "track";
  id: string;            // folder: pass to network_browse as `folder`; track: its address (the path to play)
  title: string;         // a share's file shows its name without the extension
  artist?: string; album?: string; albumArtist?: string; genre?: string;
  year?: number; trackNumber?: number; discNumber?: number;
  duration?: number;     // seconds (media servers say; shares don't)
  format?: string;       // "FLAC 24/96", "DSF", "MP3"
  art?: string;          // ask network_art(art) for the picture (lazily: only rows on screen)
};
```

The top of an SMB server lists its shares as folders; a folder's `id` is `share/sub/folder`.
The top of a media server is folder "0"; its ids are the server's own.

### Errors

Besides the usual `other`:

- `networkLogin { server }`: the SMB server wants a user name and password, or refused the ones
  given. Show the sign-in form for that server (host filled in) and call `network_add_smb`.
- `networkUnreachable { server, detail }`: the media server or share didn't answer.

## The section in each app

Mirrors the Streaming section in shape and placement, next to it:

1. **Servers.** `network_servers` at once, then `network_discover` (with a spinner) when the
   section opens and on a "Search again" action. Media servers and computers in one list, an icon
   for each kind, the detail under the name; an "offline" look for a saved server not seen now.
   An "Add a computer" action opens the SMB form: address (name or IP), user name, password
   (both optional: guest), share (optional, for servers that don't list their shares), name
   (optional). Saved servers can be forgotten (context menu / long press / swipe).
2. **Folders.** Tapping a server or folder opens it (`network_browse`); a way back up (the
   platform's back, a breadcrumb or a title with the path). Folders first as rows; tracks as
   track rows: title, artist, duration, the format as a small badge. Album art and folder art
   through `network_art`, loaded lazily, the latest few dozen MB of them kept in memory (asked
   again when a row comes back after being let go).
3. **Playing.** Tapping a track plays the folder's tracks from that one on (the queue is the
   folder's tracks, their ids as paths, with the entry's title / artist / album / duration for
   the queue's rows); "Play all" and "Add to queue" for a folder of tracks, as the Streaming
   section has them for an album. File-only actions (tag editor, show in folder, heart,
   rip check, ABX) are not offered for network tracks, as they aren't for streaming tracks.
4. **Pinned folders.** A folder (not a server's top) can be pinned: from its row's menu, or on its
   own page. The pinned ones are listed above the servers, each with its server and the folders it
   is in, and open in one go with the way back as it was walked. Kept in the app's settings as
   `net.pins`, so a settings backup carries them between devices:
   `[{"server": "smb://nas.local", "kind": "smb", "serverName": "NAS", "path": [{"folder": "Music", "title": "Music"}]}]`,
   the path from the server's top down to the folder. A server forgotten takes its pins with it. A
   pin restored where the server was never signed in opens the sign-in form, its share filled in.
5. **Errors.** `networkLogin` opens the sign-in form; `networkUnreachable` and others show in
   the section as Streaming's errors do. Every new string in every locale the app has.

Passwords are kept by the system, as the streaming services' sign-ins and the phone remote's
address are (`secrets.rs`): the Keychain on a Mac and an iPhone (there kept on this phone only,
readable once it has been unlocked after starting), the Credential Manager on Windows, the
Secret Service on Linux (a desktop without one keeps them until the app quits), and on Android
sealed with a key the Keystore holds (`Secrets.kt`), in preferences no backup takes.
Each copy of the app's data (the Tauri app and the native one on one computer, a test's folder)
files them under a name of its own (`secrets-profile`); data in the system's temporary folder
keeps them for the run only. `network.json` keeps the address, user name, name and share; a
password still in it from an older version is moved to the system's store at start or at the
next write, and the file written without it (until the store takes it, it stays where it was:
nothing is added to the file, and its only copy isn't dropped). A store that is there but locked
stops what needs the password, rather than trying the server with none. Forgetting a server
forgets its password first, and a store that won't let go of it keeps the server listed.
