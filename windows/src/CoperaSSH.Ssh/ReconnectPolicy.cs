using System.Runtime.CompilerServices;

namespace CoperaSSH.Ssh;

/// <summary>When to connect again after a dropped connection, and how long to wait first.</summary>
public sealed record ReconnectPolicy
{
    public static ReconnectPolicy Standard { get; } = new();

    public static ReconnectPolicy Never { get; } = new() { MaxAttempts = 0 };

    public TimeSpan InitialDelay { get; init; } = TimeSpan.FromSeconds(2);

    public double Multiplier { get; init; } = 2;

    public TimeSpan MaxDelay { get; init; } = TimeSpan.FromSeconds(60);

    public int MaxAttempts { get; init; } = 5;

    /// <summary><paramref name="attempt"/> counts from 1.</summary>
    public bool ShouldReconnect(SshFailure failure, int attempt)
    {
        ArgumentNullException.ThrowIfNull(failure);
        return failure.IsTransient && attempt <= MaxAttempts;
    }

    public TimeSpan DelayBefore(int attempt)
    {
        ArgumentOutOfRangeException.ThrowIfLessThan(attempt, 1);
        var seconds = InitialDelay.TotalSeconds * Math.Pow(Multiplier, attempt - 1);
        return seconds < MaxDelay.TotalSeconds ? TimeSpan.FromSeconds(seconds) : MaxDelay;
    }

    /// <summary>The whole seconds left, once a second, down to 0 when the time is up.</summary>
    public static async IAsyncEnumerable<int> CountDownAsync(
        TimeSpan delay, [EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        var second = TimeSpan.FromSeconds(1);
        for (var left = delay; left > TimeSpan.Zero; left -= second)
        {
            yield return (int)Math.Ceiling(left.TotalSeconds);
            await Task.Delay(left < second ? left : second, cancellationToken);
        }

        yield return 0;
    }
}
