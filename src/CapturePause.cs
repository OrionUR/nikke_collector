using System;
using System.Diagnostics;

namespace NikkeCollector
{
    public enum CapturePauseState
    {
        Running,
        PauseRequested,
        Paused,
        Resuming,
        RestoreRequired
    }

    public sealed class CapturePause
    {
        private readonly object gate = new object();
        private CapturePauseState state;
        private long pausedAt;
        private long pausedTicks;

        public CapturePauseState State
        {
            get { lock (gate) { return state; } }
        }

        public void Toggle()
        {
            lock (gate)
            {
                if (state == CapturePauseState.Running)
                    state = CapturePauseState.PauseRequested;
                else if (state == CapturePauseState.Paused || state == CapturePauseState.RestoreRequired)
                    state = CapturePauseState.Resuming;
            }
        }

        public bool BeginPause()
        {
            lock (gate)
            {
                if (state != CapturePauseState.PauseRequested)
                    return false;
                pausedAt = Stopwatch.GetTimestamp();
                state = CapturePauseState.Paused;
                return true;
            }
        }

        public void FinishResume(bool confirmed)
        {
            lock (gate)
            {
                if (state != CapturePauseState.Resuming)
                    return;
                if (confirmed)
                {
                    pausedTicks += Stopwatch.GetTimestamp() - pausedAt;
                    pausedAt = 0;
                }
                state = confirmed ? CapturePauseState.Running : CapturePauseState.RestoreRequired;
            }
        }

        internal long ActiveTimestamp()
        {
            lock (gate)
            {
                long now = Stopwatch.GetTimestamp();
                return (pausedAt == 0 ? now : pausedAt) - pausedTicks;
            }
        }

        public CaptureClock StartClock()
        {
            return new CaptureClock(this);
        }
    }

    public sealed class CaptureClock
    {
        private readonly CapturePause pause;
        private readonly long start;

        internal CaptureClock(CapturePause pause)
        {
            this.pause = pause;
            start = pause.ActiveTimestamp();
        }

        public TimeSpan Elapsed
        {
            get { return TimeSpan.FromSeconds((pause.ActiveTimestamp() - start) / (double)Stopwatch.Frequency); }
        }

        public long ElapsedMilliseconds
        {
            get { return (long)Elapsed.TotalMilliseconds; }
        }
    }
}
