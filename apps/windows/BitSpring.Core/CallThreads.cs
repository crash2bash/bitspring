namespace BitSpring.Core;

/// <summary>
/// The threads the blocking calls into the core run on: off the UI thread, and off .NET's thread
/// pool (a command may block for seconds, and pool threads held that long starve every other
/// task until the pool grows). Calls don't wait for each other: a call that finds no thread free
/// gets a new one, and a thread with nothing to do for a while ends. The screens have a handful
/// of calls going at once at most, so a few threads live, as the Apple app's concurrent queue has.
/// </summary>
internal sealed class CallThreads
{
    private static readonly TimeSpan IdleFor = TimeSpan.FromSeconds(30);

    // (A plain object: Monitor's Wait and Pulse work on it, not on System.Threading.Lock.)
    private readonly object gate = new();
    private readonly Queue<Action> work = new();
    /// <summary>Threads waiting for work (woken or not yet).</summary>
    private int idle;

    /// <summary>Runs <paramref name="call"/> on one of the threads. It must not throw.</summary>
    public void Run(Action call)
    {
        lock (gate)
        {
            work.Enqueue(call);
            // Every waiting thread takes one call when it wakes: if there are as many waiting as
            // calls waiting, one of them takes this one.
            if (idle >= work.Count)
            {
                Monitor.Pulse(gate);
                return;
            }
        }
        new Thread(Loop) { IsBackground = true, Name = "BitSpring core call" }.Start();
    }

    private void Loop()
    {
        while (true)
        {
            Action call;
            lock (gate)
            {
                while (work.Count == 0)
                {
                    idle++;
                    bool woken = Monitor.Wait(gate, IdleFor);
                    idle--;
                    if (!woken && work.Count == 0)
                    {
                        return;
                    }
                }
                call = work.Dequeue();
            }
            call();
        }
    }
}
