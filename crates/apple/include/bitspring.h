/*
 * bitspring.h: the C door into BitSpring's Rust core, for the Swift apps (Mac and iPhone).
 * Swift imports it as the module BitSpringFFI (module.modulemap beside it); the Rust half is
 * crates/apple/src/door.rs, and crates/apple/README.md has the rules. Written by hand: keep it
 * in step with door.rs.
 *
 * The core answers the very commands the web UI called through Tauri, by the same names, with
 * the same JSON arguments and answers (apps/desktop/src/lib/api.ts), and sends the same events.
 *
 * Strings are NUL-terminated UTF-8 (paths: the file system's own bytes). A string the core
 * returns is the caller's until it is given to bitspring_free; a string the caller passes, and
 * one the core passes to the event callback, is only valid during that call.
 *
 * An error is JSON, the shape the web UI got: {"code": "...", ...}, and
 * {"code":"other","message":"..."} for an unknown command, arguments that don't fit, a command
 * that broke, or a failure of the door itself. A few commands reject with a plain JSON string
 * instead ("some text"): read that as code "other" with that message.
 */
#ifndef BITSPRING_H
#define BITSPRING_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

#pragma clang assume_nonnull begin

/*
 * Receives every event: its name ("player", "library", "marks", "remote", "pad",
 * "streaming-login", ...), its payload as JSON, and the context given to bitspring_start,
 * untouched. Called on the core's own threads (never the main one, several at once possible),
 * maybe while the core is in the middle of something: copy what you need, hand it on and
 * return. Never call bitspring_invoke from here and wait for it.
 */
typedef void (*bitspring_event_fn)(const char *name, const char *payload_json, void *_Nullable context);

/*
 * Start the core: once per process, on the main thread (as Tauri's setup ran; the system media
 * controls hook up there). The folders must be the ones Tauri gave the old app, or users lose
 * their library, playlists and settings (README.md has them); document_dir and download_dir
 * may be NULL. version is the app's ("0.26.1"). on_event and context must stay usable, from any
 * thread, for the rest of the process: the core keeps them and never lets them go.
 *
 * Returns NULL on success; otherwise the error as JSON, to be freed with bitspring_free. A
 * second call is such an error, and changes nothing.
 */
char *_Nullable bitspring_start(const char *data_dir,
                                const char *cache_dir,
                                const char *local_data_dir,
                                const char *_Nullable document_dir,
                                const char *_Nullable download_dir,
                                const char *version,
                                bitspring_event_fn on_event,
                                void *_Nullable context);

/*
 * Run a command by its web UI name with its arguments as one JSON object (camelCase keys, as
 * api.ts passes them; NULL or "" for none). Returns the answer or the error as JSON, never NULL,
 * to be freed with bitspring_free; *ok is set to true for an answer, false for an error.
 *
 * Blocks until the command is done, which may take seconds (a device switching rates, a
 * sign-in page left open): never call it on the main thread. Any number of threads may call it
 * at once.
 */
char *bitspring_invoke(const char *command, const char *_Nullable args_json, bool *_Nullable ok);

/* Give back a string bitspring_start or bitspring_invoke returned. NULL does nothing. */
void bitspring_free(char *_Nullable json);

/* The process is ending: playback stops and the DAC goes back to the system. */
void bitspring_shutdown(void);

#pragma clang assume_nonnull end

#ifdef __cplusplus
}
#endif

#endif /* BITSPRING_H */
