using System.Diagnostics;

namespace BitSpring.Core;

/// <summary>
/// Hands every event to every subscriber. The core calls <see cref="Send"/> on its own threads,
/// several at once possible; subscribers come and go on any thread. (Public for the stand-in
/// core, which announces its own changes the same way.)
/// </summary>
public sealed class EventHub
{
    private readonly Lock gate = new();
    // Replaced whole on every change, read without the lock: a send never waits for a
    // subscription, and a subscriber's own work never runs under the lock.
    private volatile Subscription[] subscribers = [];
    private bool finished;

    /// <summary>A new subscriber: gets every event sent from now on, until the handle is disposed.</summary>
    public IDisposable Subscribe(Action<CoreEvent> onEvent)
    {
        var subscription = new Subscription(this, onEvent);
        lock (gate)
        {
            if (!finished)
            {
                subscribers = [.. subscribers, subscription];
            }
        }
        return subscription;
    }

    /// <summary>
    /// One event to every subscriber, in turn, on the calling thread. A subscriber that throws
    /// takes neither the others nor the core's thread down with it: its failure is traced.
    /// </summary>
    public void Send(CoreEvent coreEvent)
    {
        foreach (var subscriber in subscribers)
        {
            try
            {
                subscriber.OnEvent(coreEvent);
            }
            catch (Exception e)
            {
                Trace.TraceError($"BitSpring: a subscriber failed on the `{coreEvent.Name}` event: {e}");
            }
        }
    }

    /// <summary>No event reaches anyone from now on, and later subscribers get none.</summary>
    public void Finish()
    {
        lock (gate)
        {
            finished = true;
            subscribers = [];
        }
    }

    private void Unsubscribe(Subscription subscription)
    {
        lock (gate)
        {
            subscribers = Array.FindAll(subscribers, s => s != subscription);
        }
    }

    private sealed class Subscription(EventHub hub, Action<CoreEvent> onEvent) : IDisposable
    {
        public Action<CoreEvent> OnEvent { get; } = onEvent;

        public void Dispose() => hub.Unsubscribe(this);
    }
}
