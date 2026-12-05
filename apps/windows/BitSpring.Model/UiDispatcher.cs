using System.Runtime.CompilerServices;

namespace BitSpring.Model;

/// <summary>
/// The UI thread, as the stores see it: every change to what the XAML binds to happens there.
/// The app hands in its <c>DispatcherQueue</c> (<c>HasThreadAccess</c>, <c>TryEnqueue</c>);
/// tests hand in <see cref="InlineDispatcher"/>.
/// </summary>
public interface IUiDispatcher
{
    /// <summary>The caller is on the UI thread: what it does there may run at once.</summary>
    bool HasThreadAccess { get; }

    /// <summary>Runs <paramref name="action"/> on the UI thread, later.</summary>
    void Post(Action action);
}

/// <summary>
/// Runs everything at once, on the caller's thread: for tests and tools without a UI thread. With
/// the stand-in core, which answers at once too, a store's work then runs start to end inside the
/// call that started it.
/// </summary>
public sealed class InlineDispatcher : IUiDispatcher
{
    public static readonly InlineDispatcher Instance = new();

    public bool HasThreadAccess => true;

    public void Post(Action action) => action();
}

public static class UiDispatcherExtensions
{
    /// <summary>
    /// <c>await ui.Resume()</c>: goes on on the UI thread (at once when already there). After an
    /// await on the backend, whose tasks complete on its own threads, this brings a store's work
    /// back to where its state lives.
    /// </summary>
    public static UiAwaitable Resume(this IUiDispatcher ui) => new(ui);
}

/// <summary>What <see cref="UiDispatcherExtensions.Resume"/> answers: awaited, it continues on the UI thread.</summary>
public readonly struct UiAwaitable(IUiDispatcher ui) : INotifyCompletion
{
    public UiAwaitable GetAwaiter() => this;

    public bool IsCompleted => ui.HasThreadAccess;

    public void OnCompleted(Action continuation) => ui.Post(continuation);

    public void GetResult()
    {
    }
}
