using System.Text.Json;
using System.Text.Json.Serialization;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Desktop;

/// <summary>
/// How far moving the vaults of this PC into an account got, written after every step: a later try, also after a quit,
/// neither makes a second shared vault nor copies everything again. Ids and versions only.
/// </summary>
internal sealed class MoveJournal
{
    private readonly string? _path;
    private Record _record;

    /// <param name="path"><c>null</c> keeps it in memory.</param>
    internal MoveJournal(string? path)
    {
        _path = path;
        try
        {
            _record = path is not null && File.Exists(path)
                ? JsonSerializer.Deserialize(File.ReadAllBytes(path), MoveJson.Default.Record) ?? new Record()
                : new Record();
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or JsonException)
        {
            _record = new Record();
            IsUnreadable = true;
        }
    }

    /// <summary>Which account the vaults were going into is not known any more.</summary>
    internal bool IsUnreadable { get; private set; }

    /// <summary>The member whose account the vaults go into; <c>null</c> until something moves.</summary>
    internal ObjectId? Account => _record.Account;

    /// <summary>Items that have another id in the account.</summary>
    internal int Copies => _record.Vaults.Values.Sum(entry => entry.Copies.Count);

    /// <summary>
    /// False when another account began the move and did not finish it, or nobody knows which one: this one does not go on with
    /// it unasked.
    /// </summary>
    internal bool Begin(ObjectId account)
    {
        if (Account == account)
        {
            return true;
        }

        if (IsUnreadable || _record.Vaults.Count > 0)
        {
            return false;
        }

        MoveHere(account);
        return true;
    }

    /// <summary>"Move them here": what was moved into another account does not count for this one.</summary>
    internal void MoveHere(ObjectId account)
    {
        if (Account != account)
        {
            _record = new Record { Account = account };
            IsUnreadable = false;
            Save();
        }
    }

    /// <summary>The progress of a vault of this PC.</summary>
    internal Entry? Find(ObjectId source) => _record.Vaults.GetValueOrDefault(source.ToString());

    /// <summary>Starts a vault of this PC again.</summary>
    internal void Set(ObjectId source, Entry? entry)
    {
        if (entry is null)
        {
            _record.Vaults.Remove(source.ToString());
        }
        else
        {
            _record.Vaults[source.ToString()] = entry;
        }

        Save();
    }

    internal void Update(ObjectId source, Action<Entry> change)
    {
        if (Find(source) is { } entry)
        {
            change(entry);
            Save();
        }
    }

    /// <summary>
    /// The account's copy on this PC goes away, and with it what was not sent: that is copied again. The server may have an
    /// older version of it, so that it knows an item says nothing about this one.
    /// </summary>
    internal void ForgetUnsent()
    {
        var unfinished = _record.Vaults.Values.Where(entry => !entry.IsComplete).ToList();
        foreach (var entry in unfinished)
        {
            entry.Copied = new Dictionary<string, string>(entry.Arrived);
            entry.LastWritten.Clear();
            entry.Refused.Clear();
            entry.Tags.Clear();
        }

        if (unfinished.Count > 0)
        {
            Save();
        }
    }

    internal void Clear()
    {
        _record = new Record();
        IsUnreadable = false;
        if (_path is not null)
        {
            File.Delete(_path);
        }
    }

    private void Save()
    {
        if (_path is null)
        {
            return;
        }

        Directory.CreateDirectory(Path.GetDirectoryName(_path)!);
        var draft = _path + ".new";
        File.WriteAllBytes(draft, JsonSerializer.SerializeToUtf8Bytes(_record, MoveJson.Default.Record));
        File.Move(draft, _path, overwrite: true);
    }

    // With setters: what an earlier version did not write keeps its default when it is read.
    internal sealed class Record
    {
        public ObjectId? Account { get; set; }

        /// <summary>By the id of the vault of this PC.</summary>
        public Dictionary<string, Entry> Vaults { get; set; } = [];
    }

    /// <summary>One vault of this PC. Items by their id here.</summary>
    internal sealed class Entry
    {
        /// <summary>The account's vault it goes into; <c>null</c> while that one is being made.</summary>
        public ObjectId? Target { get; set; }

        /// <summary>
        /// The account's vaults before the target was asked for: after a quit in between, only a new one can be the one that was
        /// made.
        /// </summary>
        public IReadOnlyList<ObjectId>? KnownBefore { get; set; }

        /// <summary>The version of every item saved to the target. Whether the server has it is another question.</summary>
        public Dictionary<string, string> Copied { get; set; } = [];

        /// <summary>The version of every item the server accepted. What happens to it in the account later is not undone.</summary>
        public Dictionary<string, string> Arrived { get; set; } = [];

        /// <summary>The server did not take them in the copied version.</summary>
        public HashSet<string> Refused { get; set; } = [];

        /// <summary>Items that have another id in the account, where theirs is taken by another version.</summary>
        public Dictionary<string, ItemId> Copies { get; set; } = [];

        /// <summary>
        /// What the account showed of an item after each save (<see cref="Sync.ArrivalReport.Versions"/>): while it still does,
        /// nobody else changed it.
        /// </summary>
        public Dictionary<string, HashSet<string>> Written { get; set; } = [];

        /// <summary>The last of them: any other means that the server does not have the copied version.</summary>
        public Dictionary<string, string> LastWritten { get; set; } = [];

        public HashSet<string> Tags { get; set; } = [];

        /// <summary>Every item and tag reached the server.</summary>
        public bool IsComplete { get; set; }

        /// <summary>Its id in the account.</summary>
        internal ItemId IdOf(ItemId item) => Copies.TryGetValue(item.ToString(), out var copy) ? copy : item;

        internal bool HasCopied(ItemId item, string version) => Copied.GetValueOrDefault(item.ToString()) == version;

        internal bool HasArrived(ItemId item, string version) => Arrived.GetValueOrDefault(item.ToString()) == version;

        internal bool HasWritten(ItemId item, string? shown) =>
            shown is not null && Written.TryGetValue(item.ToString(), out var versions) && versions.Contains(shown);

        internal bool HasLastWritten(ItemId item, string? shown) =>
            shown is not null && LastWritten.GetValueOrDefault(item.ToString()) == shown;

        internal void Wrote(ItemId item, string version, string? shown)
        {
            var id = item.ToString();
            Copied[id] = version;
            Refused.Remove(id);
            LastWritten.Remove(id);
            if (shown is not null)
            {
                LastWritten[id] = shown;
                Written.TryAdd(id, []);
                Written[id].Add(shown);
            }
        }
    }
}

[JsonSerializable(typeof(MoveJournal.Record))]
internal sealed partial class MoveJson : JsonSerializerContext;
