using System.Security.Cryptography;
using System.Text;
using System.Threading.Channels;
using CoperaSSH.Api;
using CoperaSSH.Crypto;

namespace CoperaSSH.Sync.Tests;

/// <summary>Who makes a request: a member on one of their devices.</summary>
internal readonly record struct Caller(ObjectId UserId, ObjectId DeviceId);

/// <summary>
/// The Copera SSH API in memory (docs/api.md, docs/api-sharing.md): it makes the documented checks in the documented order,
/// and it never opens a blob. Every <see cref="FakeApi"/> is one client of it. Call it with <see cref="Gate"/> held.
/// </summary>
internal sealed partial class FakeServer
{
    internal const string Date = "2026-01-01T00:00:00.000Z";
    internal const string WorkspaceName = "Fixture Workspace";

    internal static readonly ObjectId WorkspaceId = ObjectId.Parse("64f0000000000000000000aa");

    private readonly Dictionary<string, Grant> _grants = [];
    private readonly List<Listener> _listeners = [];
    private long _counter;

    internal Lock Gate { get; } = new();

    internal Dictionary<ObjectId, User> Users { get; } = [];

    internal Dictionary<ObjectId, Device> Devices { get; } = [];

    /// <summary>Live OAuth grants.</summary>
    internal int GrantCount => _grants.Count;

    internal static ApiException Fail(int status, ApiErrorCode code) => new(status, code);

    internal static byte[] Bytes(string? text, int count) =>
        text is not null && Base64Url.Decode(text) is { } bytes && bytes.Length == count ? bytes : throw Fail(400, ApiErrorCode.ValidationError);

    internal static string Hash(string label, params ReadOnlySpan<byte[]> parts)
    {
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        hash.AppendData(Encoding.UTF8.GetBytes("termio/v1/" + label));
        foreach (var part in parts)
        {
            hash.AppendData(part);
        }

        return Base64Url.Encode(hash.GetHashAndReset());
    }

    internal ObjectId NewId() => ObjectId.Parse((0x6500_0000_0000 + ++_counter).ToString("x24", null));

    internal User UserOf(string email) => Users.Values.Single(user => user.Email == email);

    /// <summary>What the consent page and the code exchange give: a token of a member, made on first use.</summary>
    internal (string AccessToken, CoperaAccount Account) IssueGrant(string email)
    {
        var user = Users.Values.FirstOrDefault(user => user.Email == email);
        if (user is null)
        {
            user = new User(NewId(), email, email.Split('@')[0]);
            Users[user.Id] = user;
        }

        var token = $"access-{NewId()}";
        _grants[token] = new Grant(user.Id);
        return (token, new CoperaAccount(user.Name, email, WorkspaceName));
    }

    /// <summary>Copera ended the sign-in of a device. The device and its key grant stay.</summary>
    internal void RevokeGrant(ObjectId deviceId)
    {
        foreach (var token in _grants.Where(grant => grant.Value.DeviceId == deviceId).Select(grant => grant.Key).ToList())
        {
            _grants.Remove(token);
        }

        foreach (var listener in _listeners.Where(listener => listener.DeviceId == deviceId).ToList())
        {
            listener.Events.TryComplete();
            _listeners.Remove(listener);
        }
    }

    /// <summary>The refresh token was revoked, or used twice.</summary>
    internal void EndGrant(string token)
    {
        if (_grants.Remove(token, out var grant) && grant.DeviceId is { } deviceId)
        {
            RevokeGrant(deviceId);
        }
    }

    internal bool IsLive(string token) => _grants.ContainsKey(token);

    internal bool IsSignedIn(ObjectId deviceId) => _grants.Values.Any(grant => grant.DeviceId == deviceId);

    /// <summary>Every route but the session and the binding needs a device.</summary>
    internal Caller Authenticate(string? token) =>
        FindGrant(token) is { DeviceId: { } deviceId } grant ? new Caller(grant.UserId, deviceId) : throw Fail(409, ApiErrorCode.DeviceNotRegistered);

    internal ApiSession GetSession(string? token)
    {
        var grant = FindGrant(token);
        var user = Users[grant.UserId];
        return new ApiSession(user.Id, WorkspaceId, WorkspaceName, user.Name, user.Email, user.Bundle is not null, grant.DeviceId);
    }

    /// <summary>The bound device; else the hinted one, when it is the member's and signed out; else a new one.</summary>
    internal ApiDevice BindDevice(string? token, ApiBindDeviceRequest request)
    {
        var grant = FindGrant(token);
        if (grant.DeviceId is null)
        {
            var hinted = request.DeviceId is { } hint && Devices.GetValueOrDefault(hint) is { } known && known.UserId == grant.UserId && !IsSignedIn(hint)
                ? known
                : null;
            var device = hinted ?? new Device(NewId(), grant.UserId, request.Platform);
            Devices[device.Id] = device;
            grant.DeviceId = device.Id;
        }

        (Devices[grant.DeviceId.Value].Name, Devices[grant.DeviceId.Value].AppVersion) = (request.Name, request.AppVersion);
        return View(Devices[grant.DeviceId.Value], grant.DeviceId.Value);
    }

    internal void SignOut(string? token)
    {
        if (token is not null && _grants.Remove(token, out var grant) && grant.DeviceId is { } deviceId)
        {
            RemoveDevice(deviceId);
        }
    }

    internal IReadOnlyList<ApiDevice> GetDevices(Caller caller) =>
    [
        .. Devices.Values.Where(device => device.UserId == caller.UserId && (device.Grant is not null || IsSignedIn(device.Id)))
            .OrderBy(device => device.Id).Select(device => View(device, caller.DeviceId)),
    ];

    internal void DeleteDevice(Caller caller, ObjectId id)
    {
        if (Devices.GetValueOrDefault(id)?.UserId != caller.UserId)
        {
            throw Fail(400, ApiErrorCode.NotFound);
        }

        RemoveDevice(id);
    }

    internal void SignOutOthers(Caller caller)
    {
        foreach (var device in Devices.Values.Where(device => device.UserId == caller.UserId && device.Id != caller.DeviceId))
        {
            RevokeGrant(device.Id);
        }
    }

    internal void RequireProof(Caller caller, string proof)
    {
        var bundle = Users[caller.UserId].Bundle ?? throw Fail(409, ApiErrorCode.KeysNotSetUp);
        if (ProofHash(proof) != bundle.OwnerProofHash)
        {
            throw Fail(403, ApiErrorCode.InvalidKeyProof);
        }
    }

    internal ApiKeyBundle PutKeyBundle(Caller caller, ApiPutKeyBundleRequest request, string proof)
    {
        var user = Users[caller.UserId];
        if (user.Bundle is not null)
        {
            throw Fail(409, ApiErrorCode.KeysExist);
        }

        if (ProofHash(proof) != request.OwnerProofHash)
        {
            throw Fail(403, ApiErrorCode.InvalidKeyProof);
        }

        Bytes(request.DevicePublicKey, 65);
        user.Bundle = new ApiKeyBundle(
            request.IdentityPublicKey, request.IdentityPrivateWrap, request.RecoveryWrap, request.OwnerProofHash, Date);
        (Devices[caller.DeviceId].PublicKey, Devices[caller.DeviceId].Grant) = (request.DevicePublicKey, request.DeviceGrant);
        return user.Bundle;
    }

    internal ApiDeviceKeys GetDeviceKeys(Caller caller) =>
        new(caller.DeviceId, Devices[caller.DeviceId].PublicKey, Devices[caller.DeviceId].Grant);

    internal ApiDeviceKeys PutDeviceKeys(Caller caller, string publicKey, ApiDeviceGrant grant, string proof)
    {
        RequireProof(caller, proof);
        Bytes(publicKey, 65);
        (Devices[caller.DeviceId].PublicKey, Devices[caller.DeviceId].Grant) = (publicKey, grant);
        return GetDeviceKeys(caller);
    }

    internal void PutRecoveryWrap(Caller caller, string wrap, string proof)
    {
        RequireProof(caller, proof);
        Users[caller.UserId].Bundle = Users[caller.UserId].Bundle! with { RecoveryWrap = wrap };
    }

    internal ApiIdentity GetIdentity(ObjectId userId) =>
        new(userId, Users.GetValueOrDefault(userId)?.Bundle?.IdentityPublicKey ?? throw Fail(400, ApiErrorCode.NotFound));

    /// <summary>One event stream. It starts connected.</summary>
    internal ChannelReader<SyncEvent> Subscribe(Caller caller, Func<bool> isDeaf)
    {
        var events = Channel.CreateUnbounded<SyncEvent>();
        events.Writer.TryWrite(new SyncEvent.Connected());
        _listeners.Add(new Listener(caller.UserId, caller.DeviceId, events.Writer, isDeaf));
        return events.Reader;
    }

    private static string ProofHash(string proof) => Base64Url.Encode(SHA256.HashData(Bytes(proof, 32)));

    private void Send(SyncEvent syncEvent, params IEnumerable<ObjectId> users)
    {
        var targets = users.ToHashSet();
        foreach (var listener in _listeners.Where(listener => targets.Contains(listener.UserId) && !listener.IsDeaf()))
        {
            listener.Events.TryWrite(syncEvent);
        }
    }

    private Grant FindGrant(string? token) =>
        token is not null && _grants.TryGetValue(token, out var grant) ? grant : throw new ApiClientException(ApiClientError.NotSignedIn);

    private void RemoveDevice(ObjectId id)
    {
        RevokeGrant(id);
        Devices.Remove(id);
        foreach (var request in _pairings.Values.Where(entry => entry.Request.DeviceId == id).ToList())
        {
            _pairings.Remove(request.Request.Id);
        }
    }

    private ApiDevice View(Device device, ObjectId current) => new(
        device.Id, device.Name, device.Platform, Date, Date, device.Id == current, device.Grant is not null, IsSignedIn(device.Id),
        device.AppVersion);

    internal sealed class User(ObjectId id, string email, string name)
    {
        internal ObjectId Id { get; } = id;

        internal string Email { get; } = email;

        internal string Name { get; } = name;

        internal ApiKeyBundle? Bundle { get; set; }
    }

    internal sealed class Device(ObjectId id, ObjectId userId, ApiPlatform platform)
    {
        internal ObjectId Id { get; } = id;

        internal ObjectId UserId { get; } = userId;

        internal ApiPlatform Platform { get; } = platform;

        internal string Name { get; set; } = "";

        internal string? AppVersion { get; set; }

        internal string? PublicKey { get; set; }

        internal ApiDeviceGrant? Grant { get; set; }
    }

    private sealed class Grant(ObjectId userId)
    {
        internal ObjectId UserId { get; } = userId;

        internal ObjectId? DeviceId { get; set; }
    }

    private sealed record Listener(ObjectId UserId, ObjectId DeviceId, ChannelWriter<SyncEvent> Events, Func<bool> IsDeaf);
}
