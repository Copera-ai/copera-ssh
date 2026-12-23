using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using CoperaSSH.Api;
using CoperaSSH.Crypto;
using JsonArray = System.Text.Json.Nodes.JsonArray;
using JsonObject = System.Text.Json.Nodes.JsonObject;

namespace CoperaSSH.Sync.Tests;

/// <summary>
/// The JSON shapes of docs/api.md and docs/api-sharing.md, copied by hand and not from the client's records, so that a wrong
/// name or a missing field on either side shows. <see cref="HttpContractTests"/> compares the names with the documents.
/// </summary>
internal static partial class Contract
{
    /// <summary>
    /// <c>name:type</c>. <c>?</c> may be null and is always present; <c>~</c> may be left out; <c>[]</c> is a list; <c>a|b</c>
    /// is an enum; a capital letter is another shape.
    /// </summary>
    private const string Text = """
        Session: userId:oid workspaceId:oid workspaceName:text name:text email:text hasKeys:bool deviceId:oid?
        RegisterDevice: name:text platform:macos|windows appVersion:text~ deviceId:oid~
        Device: id:oid name:text platform:macos|windows appVersion:text? lastSeenAt:time createdAt:time current:bool hasGrant:bool signedIn:bool
        DeviceList: items:Device[]
        Revoked: revoked:int
        KeyBundle: identityPublicKey:key identityPrivateWrap:wrap recoveryWrap:wrap ownerProofHash:b32 createdAt:time
        PutKeyBundle: identityPublicKey:key identityPrivateWrap:wrap recoveryWrap:wrap ownerProofHash:b32 devicePublicKey:key deviceGrant:DeviceGrant
        DeviceGrant: approverPublicKey:key wrap:wrap
        DeviceKeys: deviceId:oid publicKey:key? grant:DeviceGrant?
        PutDeviceKeys: publicKey:key grant:DeviceGrant
        PutRecovery: recoveryWrap:wrap
        Identity: userId:oid identityPublicKey:key
        CreatePairing: devicePublicKey:key commitment:b32
        CreatedPairing: id:oid expiresAt:time
        PairingRequest: id:oid deviceId:oid deviceName:text devicePublicKey:key commitment:b32 approverDeviceId:oid? approverPublicKey:key? nonce:b32? grant:DeviceGrant? status:pending|responded|revealed|approved|denied|expired createdAt:time expiresAt:time
        PairingList: items:PairingRequest[]
        RespondPairing: approverPublicKey:key
        RevealPairing: nonce:b32
        ApprovePairing: wrap:wrap
        DirectoryMember: userId:oid name:text email:text hasKeys:bool
        DirectoryTeam: teamId:oid name:text memberCount:int
        DirectoryMembers: items:DirectoryMember[] nextCursor:text?
        DirectoryTeams: items:DirectoryTeam[] nextCursor:text?
        ItemEnvelope: id:iid vaultId:oid rev:int seq:int keyVersion:int blob:blob? deleted:bool updatedAt:time
        Changes: items:ItemEnvelope[] cursor:int hasMore:bool
        PutItem: baseRev:int keyVersion:int blob:blob
        DeleteItem: baseRev:int
        BatchOp: id:iid baseRev:int blob:blob? deleted:bool
        Batch: keyVersion:int ops:BatchOp[]
        BatchDone: changeSeq:int items:ItemEnvelope[]
        CreateVault: id:oid name:text kind:personal|shared grant:VaultGrant
        VaultGrant: userId:oid keyVersion:int granterId:oid ephemeralPublicKey:key wrap:wrap
        Vault: id:oid name:text kind:personal|shared ownerId:oid keyVersion:int changeSeq:int rotationPending:bool memberCount:int pendingCount:int createdAt:time updatedAt:time me:Member
        VaultList: items:Vault[]
        RenameVault: name:text
        RotateVault: fromKeyVersion:int keyVersion:int grants:VaultGrant[] pendingUserIds:oid[] items:RotateItem[]
        RotateItem: id:iid baseRev:int blob:blob
        Rotated: keyVersion:int changeSeq:int
        ToUser: userId:oid
        AccessEntry: principalType:user|team principalId:oid name:text role:manager|editor|viewer memberCount:int? addedBy:oid addedAt:time
        AccessList: items:AccessEntry[]
        PutAccess: principalType:user|team principalId:oid role:manager|editor|viewer
        PatchAccess: role:manager|editor|viewer
        Member: userId:oid name:text email:text role:owner|manager|editor|viewer state:pending|active sources:Source[] identityPublicKey:key? joinedAt:time grantedAt:time? grant:VaultGrant? pin:Pin?
        MemberList: items:Member[]
        Source: principalType:user|team principalId:oid name:text role:manager|editor|viewer
        Pin: kind:verified|tofu pin:pin updatedAt:time
        PutPin: kind:verified|tofu pin:pin
        GrantMember: grant:VaultGrant
        Verification: id:oid vaultId:oid vaultName:text initiatorId:oid initiatorName:text responderId:oid responderName:text initiatorPublicKey:key responderPublicKey:key? round:int commitment:b32? initiatorNonce:b32? responderNonce:b32? initiatorConfirmed:bool responderConfirmed:bool status:pending|accepted|responded|revealed|completed|declined|cancelled|expired createdAt:time expiresAt:time roundExpiresAt:time?
        Verifications: incoming:Verification[] outgoing:Verification[]
        AcceptVerification: commitment:b32
        RoundNonce: round:int nonce:b32
        RoundPin: round:int pin:pin
        VaultEvent: vaultId:oid changeSeq:int
        MembershipEvent: vaultId:oid reason:created|updated|deleted|access-changed|member-added|grant-needed|member-granted|member-removed|member-left|role-changed|pin-updated|rotated|owner-changed userId:oid?
        VerificationEvent: id:oid vaultId:oid status:pending|accepted|responded|revealed|completed|declined|cancelled|expired round:int
        """;

    internal static IReadOnlyDictionary<string, Field[]> Shapes { get; } = Text.Split('\n', StringSplitOptions.TrimEntries)
        .Select(line => line.Split(": ", 2)).ToDictionary(parts => parts[0], parts => parts[1].Split(' ').Select(Field.Parse).ToArray());

    /// <summary>What is wrong with a value, if anything.</summary>
    internal static IEnumerable<string> Check(string shape, JsonNode? value, string at)
    {
        if (value is not JsonObject json)
        {
            return [$"{at} is not a {shape}"];
        }

        var fields = Shapes[shape];
        return json.Select(pair => pair.Key).Except(fields.Select(field => field.Name)).Select(name => $"{at}.{name} is not in {shape}")
            .Concat(fields.SelectMany(field => json.TryGetPropertyValue(field.Name, out var member)
                ? field.Check(member, $"{at}.{field.Name}")
                : field.IsOptional ? [] : [$"{at}.{field.Name} is missing"]));
    }

    /// <summary>
    /// The whole answer the documents promise: the client's records leave out what is null, and one field they do not read.
    /// </summary>
    internal static void Complete(string shape, JsonNode? value)
    {
        if (value is not JsonObject json)
        {
            return;
        }

        if (shape == "PairingRequest")
        {
            json["createdAt"] = FakeServer.Date;
        }

        foreach (var field in Shapes[shape])
        {
            if (field.IsNullable && !json.ContainsKey(field.Name))
            {
                json[field.Name] = null;
            }

            if (Shapes.ContainsKey(field.Type))
            {
                foreach (var child in json[field.Name] is JsonArray list ? list.ToArray() : [json[field.Name]])
                {
                    Complete(field.Type, child);
                }
            }
        }
    }

    /// <summary>What a newer server may send: clients MUST ignore it.</summary>
    internal static void AddUnknownFields(JsonNode? value)
    {
        foreach (var child in value is JsonObject json ? json.Select(pair => pair.Value) : value is JsonArray list ? list : [])
        {
            AddUnknownFields(child);
        }

        if (value is JsonObject target)
        {
            target["fromTheFuture"] = new JsonObject { ["nested"] = true };
        }
    }

    internal sealed partial record Field(string Name, string Type, bool IsNullable, bool IsOptional, bool IsList)
    {
        internal static Field Parse(string text)
        {
            var parts = text.Split(':');
            return new Field(
                parts[0], parts[1].TrimEnd('?', '~', '[', ']'), parts[1].EndsWith('?'), parts[1].EndsWith('~'),
                parts[1].EndsWith("[]", StringComparison.Ordinal));
        }

        internal IEnumerable<string> Check(JsonNode? value, string at) =>
            IsList
                ? value is JsonArray list ? list.SelectMany((item, index) => CheckOne(item, $"{at}[{index}]")) : [$"{at} is not a list"]
                : value is null && IsNullable ? [] : CheckOne(value, at);

        private IEnumerable<string> CheckOne(JsonNode? value, string at) =>
            Shapes.ContainsKey(Type) ? Contract.Check(Type, value, at) : IsValid(value) ? [] : [$"{at} is not {Type}"];

        private bool IsValid(JsonNode? value) => (value?.GetValueKind(), Type) switch
        {
            (JsonValueKind.True or JsonValueKind.False, "bool") => true,
            (JsonValueKind.Number, "int") => value!.AsValue().TryGetValue<long>(out var number) && number >= 0,
            (JsonValueKind.String, _) => IsValid(value!.GetValue<string>()),
            _ => false,
        };

        private bool IsValid(string text) => Type switch
        {
            "text" => true,
            "oid" => ObjectIdPattern().IsMatch(text),
            "iid" => text.Length == 22 && HasSize(text, 16),
            "time" => DateTimeOffset.TryParseExact(text, "yyyy-MM-ddTHH:mm:ss.fffZ", CultureInfo.InvariantCulture, DateTimeStyles.None, out _),
            "b32" => HasSize(text, 32),
            "key" => HasSize(text, 65, first: 4),
            "wrap" => HasSize(text, 61, first: 1),
            "pin" => HasSize(text, 94, first: 1),
            "blob" => Base64Url.Decode(text) is { Length: >= 93 and <= 65_565 } blob && (blob.Length - 29) % 64 == 0 && blob[0] == 1,
            _ => Type.Contains('|') && Type.Split('|').Contains(text),
        };

        private static bool HasSize(string text, int size, byte? first = null) =>
            Base64Url.Decode(text) is { } bytes && bytes.Length == size && (first is null || bytes[0] == first);

        [GeneratedRegex("^[0-9a-f]{24}$")]
        private static partial Regex ObjectIdPattern();
    }
}
