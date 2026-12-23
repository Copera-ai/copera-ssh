using System.Globalization;
using CoperaSSH.Crypto;

namespace CoperaSSH.Core;

/// <summary>
/// Maps models to and from the item JSON of docs/E2E.md §8.2. Known fields become properties; everything else stays in
/// <see cref="VaultItem.Extras"/> and is written back unchanged. Absent and <c>null</c> both mean "not set"; unset fields
/// are not written.
/// </summary>
public static class ItemDocument
{
    private const string KindField = "kind";

    private static readonly string[] Rfc3339Formats = ["yyyy-MM-dd'T'HH:mm:ssK", "yyyy-MM-dd'T'HH:mm:ss.FFFFFFFK"];

    public static JsonObject Encode(VaultItem item)
    {
        ArgumentNullException.ThrowIfNull(item);
        return item switch
        {
            Host host => Document(ItemKind.Host, host.Extras,
                ("address", Text(host.Address)),
                ("label", Text(host.Label.NonBlank())),
                ("comment", Text(host.Comment.NonBlank())),
                ("port", Number(host.Port)),
                ("username", Text(host.Username.NonBlank())),
                ("password", Text(NonEmpty(host.Password))),
                ("keyId", Text(host.KeyId?.ToString())),
                ("startupCommand", Text(host.StartupCommand.NonBlank())),
                ("parentId", Text(host.ParentId?.ToString())),
                ("tags", host.Tags.Count > 0 ? JsonValue.From(host.Tags) : null),
                ("terminalTheme", Text(host.TerminalTheme))),
            HostGroup group => Document(ItemKind.Group, group.Extras,
                ("name", Text(group.Name)),
                ("parentId", Text(group.ParentId?.ToString())),
                ("port", Number(group.Port)),
                ("username", Text(group.Username.NonBlank())),
                ("password", Text(NonEmpty(group.Password))),
                ("keyId", Text(group.KeyId?.ToString()))),
            KeyItem key => Document(ItemKind.Key, key.Extras,
                ("label", Text(key.Label)),
                ("keyType", Text(key.KeyType)),
                ("privateKey", Text(key.PrivateKey)),
                ("publicKey", Text(key.PublicKey)),
                ("passphrase", Text(NonEmpty(key.Passphrase)))),
            KnownHost knownHost => Document(ItemKind.KnownHost, knownHost.Extras,
                ("hostPattern", Text(knownHost.HostPattern)),
                ("port", Number(knownHost.Port)),
                ("keyType", Text(knownHost.KeyType)),
                ("publicKey", Text(knownHost.PublicKey)),
                ("addedAt", Text(knownHost.AddedAt.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture)))),
            _ => item.Extras,
        };
    }

    /// <summary>
    /// Decodes one document. An unknown kind and a malformed known kind come back as <see cref="UnknownItem"/>, so nothing is
    /// ever dropped.
    /// </summary>
    public static VaultItem Decode(JsonObject document, ItemId id, ObjectId vaultId)
    {
        ArgumentNullException.ThrowIfNull(document);
        var fields = new Fields(document);
        VaultItem? item = fields.Text(KindField) switch
        {
            ItemKind.Host when fields.Text("address") is { } address => new Host
            {
                VaultId = vaultId,
                Address = address,
                Label = fields.Text("label"),
                Comment = fields.Text("comment"),
                Port = fields.Port(),
                Username = fields.Text("username"),
                Password = fields.Text("password"),
                KeyId = fields.Id("keyId"),
                StartupCommand = fields.Text("startupCommand"),
                ParentId = fields.Id("parentId"),
                Tags = fields.Texts("tags"),
                TerminalTheme = fields.Text("terminalTheme"),
            },
            ItemKind.Group when fields.Text("name") is { } name => new HostGroup
            {
                VaultId = vaultId,
                Name = name,
                ParentId = fields.Id("parentId"),
                Port = fields.Port(),
                Username = fields.Text("username"),
                Password = fields.Text("password"),
                KeyId = fields.Id("keyId"),
            },
            ItemKind.Key when fields.Text("label") is { } label && fields.Text("keyType") is { } keyType => new KeyItem
            {
                VaultId = vaultId,
                Label = label,
                KeyType = keyType,
                PrivateKey = fields.Text("privateKey") ?? "",
                PublicKey = fields.Text("publicKey") ?? "",
                Passphrase = fields.Text("passphrase"),
            },
            ItemKind.KnownHost when fields.Text("hostPattern") is { } pattern && fields.Text("keyType") is { } keyType
                && fields.Text("publicKey") is { } publicKey => new KnownHost
                {
                    VaultId = vaultId,
                    HostPattern = pattern,
                    Port = fields.Port() ?? EffectiveConfig.DefaultPort,
                    KeyType = keyType,
                    PublicKey = publicKey,
                    AddedAt = ParseDate(fields.Text("addedAt")) ?? DateTimeOffset.UnixEpoch,
                },
            _ => null,
        };
        return item is null
            ? new UnknownItem { Id = id, VaultId = vaultId, Extras = document }
            : item with { Id = id, Extras = fields.Remaining };
    }

    /// <summary>
    /// The kind, the known fields that are set, then the extras. An extra under the name of a known field is a malformed
    /// value; it survives until the user sets that field.
    /// </summary>
    private static JsonObject Document(string kind, JsonObject extras, params ReadOnlySpan<(string Name, JsonValue? Value)> known)
    {
        List<KeyValuePair<string, JsonValue>> members = [new(KindField, JsonValue.From(kind))];
        foreach (var (name, value) in known)
        {
            if (value is not null)
            {
                members.Add(new(name, value));
            }
        }

        var written = members.Select(member => member.Key).ToHashSet(StringComparer.Ordinal);
        members.AddRange(extras.Members.Where(member => !written.Contains(member.Key)));
        return JsonObject.Create(members);
    }

    private static JsonValue? Text(string? value) => value is null ? null : JsonValue.From(value);

    private static JsonValue? Number(int? value) => value is { } number ? JsonValue.From(number) : null;

    /// <summary>A password is kept exactly as typed, spaces included.</summary>
    private static string? NonEmpty(string? value) => string.IsNullOrEmpty(value) ? null : value;

    /// <summary>RFC 3339, with or without fractional seconds.</summary>
    private static DateTimeOffset? ParseDate(string? text) =>
        DateTimeOffset.TryParseExact(
            text, Rfc3339Formats, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out var date)
            ? date
            : null;

    /// <summary>
    /// Takes known fields out of a document. A field of the wrong shape reads as unset but is not taken, so it lands in the
    /// extras; a JSON <c>null</c> is dropped.
    /// </summary>
    private sealed class Fields(JsonObject document)
    {
        private readonly HashSet<string> _taken = new(StringComparer.Ordinal);

        internal JsonObject Remaining => JsonObject.Create(document.Members.Where(member => !_taken.Contains(member.Key)));

        internal string? Text(string name) => Take(name, value => value.AsString());

        internal int? Port() => (int?)Take(
            "port", value => value.AsInteger() is { } port and >= EffectiveConfig.MinPort and <= EffectiveConfig.MaxPort ? port : (long?)null);

        internal ItemId? Id(string name) => Take(name, value => ItemId.TryParse(value.AsString(), out var id) ? id : (ItemId?)null);

        internal ValueList<string> Texts(string name) =>
            Take(name, value => value is JsonArray array && array.Values.All(entry => entry is JsonString)
                ? (ValueList<string>)[.. array.Values.Select(entry => entry.AsString()!)]
                : null) ?? [];

        private T? Take<T>(string name, Func<JsonValue, T?> read)
        {
            if (document[name] is not { } value)
            {
                return default;
            }

            var result = value is JsonNull ? default : read(value);
            if (value is JsonNull || result is not null)
            {
                _taken.Add(name);
            }

            return result;
        }
    }
}
