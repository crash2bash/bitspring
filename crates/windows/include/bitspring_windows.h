/*
 * bitspring_windows.h: the C door into BitSpring's Rust core, for the Windows app (WinUI 3,
 * C#), exported by bitspring_windows.dll. C# declares these functions itself ([LibraryImport]
 * with UTF-8 string marshalling, the callback an [UnmanagedCallersOnly] method); this header is
 * the contract it follows. The Rust half is crates/windows/src/door.rs, and
 * crates/windows/README.md has the rules. Written by hand: keep it in step with door.rs.
 *
 * The core answers the very commands the web UI called through Tauri, by the same names, with
 * the same JSON arguments and answers (apps/desktop/src/lib/api.ts), and sends the same events.
 *
 * Strings are NUL-terminated UTF-8, paths included (not UTF-16, not the ANSI code page). A
 * string the core returns is the caller's until it is given to bitspring_free; a string the
 * caller passes, and one the core passes to the event callback, is only valid during that call.
 * bool is C's: one byte (in C#, [MarshalAs(UnmanagedType.U1)], not the four-byte Win32 BOOL).
 * Every function, the callback included, uses the C calling convention (cdecl; x64 and ARM64
 * have only one).
 *
 * An error is JSON, the shape the web UI got: {"code": "...", ...}, and
 * {"code":"other","message":"..."} for an unknown command, arguments that don't fit, a command
 * that broke, a required argument left NULL, text that isn't UTF-8, or a failure of the door
 * itself. A few commands reject with a plain JSON string instead ("some text"): read that as
 * code "other" with that message.
 *
 * No pointer may be NULL unless its comment says it may.
 */
#ifndef BITSPRING_WINDOWS_H
#define BITSPRING_WINDOWS_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Receives every event: its name ("player", "library", "marks", "remote", "streaming-login",
 * ...), its payload as JSON, and the context given to bitspring_start, untouched (it may be
 * NULL). Called on the core's own threads (never the UI thread, several at once possible), maybe
 * while the core is in the middle of something: copy what you need, hand it on (to the UI's
 * DispatcherQueue) and return. Never call bitspring_invoke from here and wait for it.
 */
typedef void (*bitspring_event_fn)(const char *name, const char *payload_json, void *context);

/*
 * Start the core: once per process, on the UI thread, after the main window exists (as Tauri's
 * setup ran; the system media controls bind to that window). The folders must be the ones Tauri
 * gave the old app, or users lose their library, playlists and settings (README.md has them);
 * document_dir and download_dir may be NULL. version is the app's ("0.28.0"). channel is the
 * build's: "website" (the website's installer: the only one that updates itself, and only as a
 * release build), "store" (the Microsoft Store's MSIX) or "dev" (a development build); NULL is
 * "dev", anything else an error. hwnd is the main window's HWND, alive for the rest of the process, or NULL for no system media controls (media
 * keys, the volume flyout's player). on_event and context must stay usable, from any thread, for
 * the rest of the process: the core keeps them and never lets them go.
 *
 * Returns NULL on success; otherwise the error as JSON, to be freed with bitspring_free. A
 * second call is such an error, and changes nothing.
 */
char *bitspring_start(const char *data_dir,
                      const char *cache_dir,
                      const char *local_data_dir,
                      const char *document_dir, /* nullable */
                      const char *download_dir, /* nullable */
                      const char *version,
                      const char *channel,      /* nullable: "dev" */
                      void *hwnd,               /* nullable: no system media controls */
                      bitspring_event_fn on_event,
                      void *context);           /* nullable */

/*
 * Run a command by its web UI name with its arguments as one JSON object (camelCase keys, as
 * api.ts passes them; NULL or "" for none). Returns the answer or the error as JSON, never NULL,
 * to be freed with bitspring_free; *ok (when ok isn't NULL) is set to true for an answer, false
 * for an error.
 *
 * Blocks until the command is done, which may take seconds (a device switching rates, a
 * sign-in page left open): never call it on the UI thread. Any number of threads may call it at
 * once.
 */
char *bitspring_invoke(const char *command,
                       const char *args_json, /* nullable */
                       bool *ok);             /* nullable */

/* Give back a string bitspring_start or bitspring_invoke returned. NULL does nothing. */
void bitspring_free(char *json /* nullable */);

/* The process is ending: playback stops and the DAC goes back to the system. */
void bitspring_shutdown(void);

#ifdef __cplusplus
}
#endif

#endif /* BITSPRING_WINDOWS_H */
