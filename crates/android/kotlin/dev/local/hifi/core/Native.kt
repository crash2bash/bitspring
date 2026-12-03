package dev.local.hifi.core

import android.content.Context

/**
 * An error from the Rust core. [message] is the error as JSON, as the web UI got it:
 * `{"code": "...", ...}` (`{"code":"other","message":"..."}` for anything without a code).
 * Thrown by Rust (crates/android/src/glue.rs) through its one-String constructor.
 */
class CoreException(json: String) : Exception(json) {
  /** The error JSON (the same as [message]). */
  val json: String get() = message ?: ""
}

/**
 * The Rust core: the command layer the web UI used to reach through Tauri, with the same
 * command names, the same JSON arguments and answers (apps/desktop/src/lib/api.ts) and the
 * same events. The other half of this file is crates/android/src/glue.rs; crates/android/README.md
 * has the rules. Loading this object loads libbitspring.so, which also holds the native methods
 * of MainActivity, PlaybackService and UsbAudio: touch it (call [start]) in
 * `Application.onCreate`, before any of those can be called.
 */
object Native {
  init {
    System.loadLibrary("bitspring")
  }

  /** Receives every event the core sends. */
  fun interface Listener {
    /**
     * Event [name] (`player`, `library`, `marks`, `remote`, `streaming-login`, ...) with its
     * [payload] as JSON. Called on the core's own threads, never the main one, and possibly while
     * the core is in the middle of something: hand the event on (a channel, a flow) and return;
     * never call [invoke] from here and wait for it. An exception thrown here is logged and lost.
     */
    fun onEvent(name: String, payload: String)
  }

  /** Who gets the events; set it before [start] (start-up already sends some). */
  @Volatile
  var listener: Listener? = null

  /**
   * Start the core, once per process (a second call throws). [context]: any Context; the core
   * keeps the Application's. The folders must be the ones Tauri gave the old app, or a user's
   * library, playlists and settings are not found again (crates/android/README.md lists them).
   * [version]: the app's version name ("0.26.1").
   * @throws CoreException when the core could not start.
   */
  @JvmStatic
  external fun start(
    context: Context,
    dataDir: String,
    cacheDir: String,
    localDataDir: String,
    documentDir: String?,
    downloadDir: String?,
    version: String,
  )

  /**
   * Run [command] with [argsJson] (a JSON object, "" for none) and return its answer as UTF-8
   * JSON. Blocks until the command is done, which may take seconds: call it off the main thread.
   * Any number of threads may call it at once.
   * @throws CoreException with the command's error, or when there is no such command.
   */
  @JvmStatic
  external fun invoke(command: String, argsJson: String): ByteArray

  /** The process is ending: let go of the DAC. */
  @JvmStatic
  external fun shutdown()

  /** Called by Rust, by name, on the core's threads (keep it from R8: see the README). */
  @JvmStatic
  fun onEvent(name: String, payload: String) {
    listener?.onEvent(name, payload)
  }
}
