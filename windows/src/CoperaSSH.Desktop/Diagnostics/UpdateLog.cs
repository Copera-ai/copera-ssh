using System.Globalization;

namespace CoperaSSH.Desktop;

/// <summary>What the updater did, in one small file of the logs folder. The lines carry no personal data. Safe from any thread.</summary>
/// <param name="fileName">Another file, for another part of the app.</param>
public sealed class UpdateLog(string logsDirectory, string fileName = "updates.log")
{
    private const int MaxBytes = 64 * 1024;

    private readonly Lock _gate = new();

    public string FilePath { get; } = Path.Combine(logsDirectory, fileName);

    public void Write(string line)
    {
        lock (_gate)
        {
            try
            {
                Directory.CreateDirectory(logsDirectory);
                if (new FileInfo(FilePath) is { Exists: true, Length: > MaxBytes })
                {
                    File.Move(FilePath, FilePath + ".old", overwrite: true);
                }

                File.AppendAllText(FilePath, string.Create(CultureInfo.InvariantCulture, $"{DateTimeOffset.UtcNow:u} {line}\n"));
            }
            catch (Exception failure) when (failure is IOException or UnauthorizedAccessException)
            {
                // A log must never get in the way of an update.
            }
        }
    }
}
