namespace CoperaSSH.Smoke;

/// <summary>
/// The data folder. It remembers the names of the vaults a run makes, so that the next run can delete what an interrupted one
/// left behind.
/// </summary>
internal sealed class SmokeFolder
{
    private const string RecordName = "smoke-vaults.txt";

    private readonly string _path;

    /// <exception cref="FormatException">It has files of something else, such as the app.</exception>
    internal SmokeFolder(string path)
    {
        _path = path;
        if (Directory.Exists(path) && !File.Exists(Record) && Directory.EnumerateFileSystemEntries(path).Any())
        {
            throw new FormatException("--data has files that are not of this program. Choose a new folder.");
        }

        Directory.CreateDirectory(path);
        File.AppendAllText(Record, "");
    }

    private string Record => Path.Combine(_path, RecordName);

    internal string Of(string device) => Path.Combine(_path, device);

    internal IReadOnlyList<string> GetVaultNames() => File.ReadAllLines(Record);

    internal void AddVaultName(string name) => File.AppendAllLines(Record, [name]);

    internal void RemoveVaultName(string name) => File.WriteAllLines(Record, [.. GetVaultNames().Where(line => line != name)]);
}
