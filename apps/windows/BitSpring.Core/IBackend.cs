namespace BitSpring.Core;

/// <summary>
/// One event from the core: its name (<c>player</c>, <c>library</c>, <c>marks</c>,
/// <c>remote</c>, <c>streaming-login</c>, ...) and its payload as JSON (often <c>null</c>: most
/// events only say that something changed, and the screen asks again).
/// </summary>
public readonly record struct CoreEvent(string Name, string PayloadJson);

/// <summary>
/// What the screens talk to: the Rust core (<see cref="RustBackend"/>) in the app, a stand-in in
/// design work and tests. The commands, their arguments and answers are the web UI's
/// (apps/desktop/src/lib/api.ts), by the same names.
/// </summary>
public interface IBackend
{
    /// <summary>
    /// Runs <paramref name="command"/> with its arguments as one JSON object (camelCase keys, as
    /// api.ts passes them; null for none). Answers the command's JSON as UTF-8; fails with a
    /// <see cref="CoreException"/> carrying the command's error. A command may take seconds: the
    /// call never blocks the caller's thread, and the task completes on a thread of the
    /// backend's own (never the UI thread).
    /// </summary>
    Task<byte[]> InvokeAsync(string command, string? argsJson = null);

    /// <summary>
    /// Hands every event from now on to <paramref name="onEvent"/>, until the returned handle is
    /// disposed. It is called on the backend's own threads, several at once possible: copy what
    /// it needs, pass it on (to the UI's dispatcher) and return; never wait there for a command.
    /// </summary>
    IDisposable Subscribe(Action<CoreEvent> onEvent);
}
