namespace CoperaSSH.Sftp;

/// <summary>The bytes of one transfer: total, smoothed rate, and when the next snapshot is due.</summary>
internal sealed class TransferMeter(TimeProvider? time = null)
{
    private const double SampleSeconds = 0.25;
    private const double Smoothing = 0.3;

    private readonly TimeProvider _time = time ?? TimeProvider.System;
    private readonly Lock _lock = new();
    private long _bytes;
    private long _sampleBytes;
    private long? _sampleTime;
    private long? _snapshotTime;
    private double _rate;

    internal (long Bytes, double Rate) Reading
    {
        get
        {
            lock (_lock)
            {
                return (_bytes, _rate);
            }
        }
    }

    /// <summary>True when a snapshot is due.</summary>
    internal bool Add(int count, TimeSpan interval)
    {
        lock (_lock)
        {
            _bytes += count;
            var now = _time.GetTimestamp();
            _sampleTime ??= now;
            var seconds = _time.GetElapsedTime(_sampleTime.Value, now).TotalSeconds;
            if (seconds >= SampleSeconds)
            {
                var rate = (_bytes - _sampleBytes) / seconds;
                _rate = _rate == 0 ? rate : ((1 - Smoothing) * _rate) + (Smoothing * rate);
                (_sampleTime, _sampleBytes) = (now, _bytes);
            }

            if (_snapshotTime is { } last && _time.GetElapsedTime(last, now) < interval)
            {
                return false;
            }

            _snapshotTime = now;
            return true;
        }
    }
}
