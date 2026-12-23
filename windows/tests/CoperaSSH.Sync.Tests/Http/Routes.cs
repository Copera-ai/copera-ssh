using System.Text.Json;
using CoperaSSH.Api;
using CoperaSSH.Crypto;
using Microsoft.AspNetCore.Http;

namespace CoperaSSH.Sync.Tests;

/// <summary>A request that has the documented shape.</summary>
internal sealed record RouteCall(
    FakeServer Server, string Token, Caller Caller, IReadOnlyDictionary<string, string> Parameters, IQueryCollection Query, byte[] Body, string Proof)
{
    internal ObjectId Id => IdOf("id");

    internal ItemId ItemId => ItemId.Parse(Parameters["itemId"]);

    internal ObjectId IdOf(string name) => ObjectId.Parse(Parameters[name]);

    internal T Read<T>() => ApiJson.Decode<T>(Body);

    internal string Text(string field) => Read<Dictionary<string, string>>()[field];

    internal int? Number(string name) => Query.TryGetValue(name, out var value) ? int.Parse(value!, null) : null;
}

/// <summary>The route tables of the documents, each with what the <see cref="FakeServer"/> does for it.</summary>
/// <param name="Name"><c>GET /vaults/:id</c></param>
/// <param name="IsProven">✱</param>
/// <param name="Request">Shape of the body, if there is one.</param>
/// <param name="Response">Shape of the answer; <c>null</c> is a 204.</param>
internal sealed record Route(string Name, bool IsProven, string? Request, string? Response, Func<RouteCall, byte[]> Handle)
{
    private readonly string[] _segments = Name.Split(' ')[1].Split('/');

    internal static IReadOnlyList<Route> All { get; } =
    [
        Get("/session", "Session", call => call.Server.GetSession(call.Token)) with { NeedsDevice = false },
        Send("POST /devices", "RegisterDevice", "Device", call => call.Server.BindDevice(call.Token, call.Read<ApiBindDeviceRequest>())) with { NeedsDevice = false, Status = 201 },
        List("/devices", "DeviceList", call => call.Server.GetDevices(call.Caller)),
        Do("DELETE /devices/:id", call => call.Server.DeleteDevice(call.Caller, call.Id)),
        Do("DELETE /devices/current", call => call.Server.SignOut(call.Token)),
        new("POST /devices/sign-out-others", false, null, "Revoked", call =>
        {
            var before = call.Server.GrantCount;
            call.Server.SignOutOthers(call.Caller);
            return JsonSerializer.SerializeToUtf8Bytes(new { revoked = before - call.Server.GrantCount });
        }),

        Get("/keys/bundle", "KeyBundle", call => call.Server.Users[call.Caller.UserId].Bundle ?? throw FakeServer.Fail(400, ApiErrorCode.NotFound)),
        Prove("PUT /keys/bundle", "PutKeyBundle", "KeyBundle", call => call.Server.PutKeyBundle(call.Caller, call.Read<ApiPutKeyBundleRequest>(), call.Proof)) with { Status = 201 },
        Get("/keys/device", "DeviceKeys", call => call.Server.GetDeviceKeys(call.Caller)),
        Prove("PUT /keys/device", "PutDeviceKeys", "DeviceKeys", call =>
            call.Read<PutDeviceKeysBody>() is var body ? call.Server.PutDeviceKeys(call.Caller, body.PublicKey, body.Grant, call.Proof) : null!),
        Do("PUT /keys/recovery", call => call.Server.PutRecoveryWrap(call.Caller, call.Text("recoveryWrap"), call.Proof)) with { IsProven = true, Request = "PutRecovery" },
        Get("/users/:id/identity", "Identity", call => call.Server.GetIdentity(call.Id)),

        Send("POST /keys/pairing", "CreatePairing", "CreatedPairing", call => call.Server.CreatePairing(call.Caller, call.Text("devicePublicKey"), call.Text("commitment"))) with { Status = 201 },
        List("/keys/pairing", "PairingList", call => call.Server.GetOpenPairings(call.Caller)) with { Query = ["status"] },
        Get("/keys/pairing/:id", "PairingRequest", call => call.Server.GetPairing(call.Caller, call.Id)),
        Send("POST /keys/pairing/:id/respond", "RespondPairing", "PairingRequest", call => call.Server.RespondPairing(call.Caller, call.Id, call.Text("approverPublicKey"))),
        Send("POST /keys/pairing/:id/reveal", "RevealPairing", "PairingRequest", call => call.Server.RevealPairing(call.Caller, call.Id, call.Text("nonce"))),
        Prove("POST /keys/pairing/:id/approve", "ApprovePairing", "PairingRequest", call => call.Server.ApprovePairing(call.Caller, call.Id, call.Text("wrap"), call.Proof)),
        Send("POST /keys/pairing/:id/deny", null, "PairingRequest", call => call.Server.DenyPairing(call.Caller, call.Id)),

        Get("/directory/members", "DirectoryMembers", call => call.Server.FindMembers(call.Query["query"], call.Query["cursor"], call.Number("limit"))) with { NeedsDevice = false, Query = ["query", "cursor", "limit"] },
        Get("/directory/teams", "DirectoryTeams", call => call.Server.FindTeams(call.Query["query"], call.Query["cursor"], call.Number("limit"))) with { NeedsDevice = false, Query = ["query", "cursor", "limit"] },

        Get("/vaults/:id/changes", "Changes", call => call.Server.GetChanges(call.Caller, call.Id, call.Number("cursor") ?? 0, call.Number("limit"))) with { Query = ["cursor", "limit"] },
        Send("PUT /vaults/:id/items/:itemId", "PutItem", "ItemEnvelope", call => call.Server.PutItem(call.Caller, call.Id, call.ItemId, call.Read<ApiPutItemRequest>())),
        Send("DELETE /vaults/:id/items/:itemId", "DeleteItem", "ItemEnvelope", call => call.Server.DeleteItem(call.Caller, call.Id, call.ItemId, call.Read<BaseRevBody>().BaseRev)),
        Send("POST /vaults/:id/items/batch", "Batch", "BatchDone", call => call.Server.Batch(call.Caller, call.Id, call.Read<ApiBatchRequest>())),
        new("GET /events", false, null, null, _ => throw new InvalidOperationException("a stream")),

        List("/vaults", "VaultList", call => call.Server.GetVaults(call.Caller)),
        Prove("POST /vaults", "CreateVault", "Vault", call => call.Server.CreateVault(call.Caller, call.Read<ApiCreateVaultRequest>(), call.Proof)) with { Status = 201 },
        Get("/vaults/:id", "Vault", call => call.Server.GetVault(call.Caller, call.Id)),
        Send("PATCH /vaults/:id", "RenameVault", "Vault", call => call.Server.RenameVault(call.Caller, call.Id, call.Text("name"))),
        Do("DELETE /vaults/:id", call => call.Server.DeleteVault(call.Caller, call.Id, call.Proof)) with { IsProven = true },
        Prove("POST /vaults/:id/rotate", "RotateVault", "Rotated", call => call.Server.RotateVault(call.Caller, call.Id, call.Read<ApiRotateVaultRequest>(), call.Proof)),
        Prove("POST /vaults/:id/owner", "ToUser", "Vault", call => call.Server.TransferOwnership(call.Caller, call.Id, ObjectId.Parse(call.Text("userId")), call.Proof)),

        List("/vaults/:id/access", "AccessList", call => call.Server.GetAccess(call.Caller, call.Id)),
        Prove("PUT /vaults/:id/access", "PutAccess", "AccessEntry", call => call.Server.PutAccess(call.Caller, call.Id, call.Read<ApiPutAccessRequest>(), call.Proof)) with { Status = 201 },
        Prove("PATCH /vaults/:id/access/:principalType/:principalId", "PatchAccess", "AccessEntry", call =>
            call.Server.UpdateAccess(call.Caller, call.Id, PrincipalOf(call), call.IdOf("principalId"), call.Read<RoleBody>().Role, call.Proof)),
        Do("DELETE /vaults/:id/access/:principalType/:principalId", call => call.Server.DeleteAccess(call.Caller, call.Id, PrincipalOf(call), call.IdOf("principalId"))),

        List("/vaults/:id/members", "MemberList", call => call.Server.GetMembers(call.Caller, call.Id)),
        Prove("POST /vaults/:id/members/:userId/grant", "GrantMember", "Member", call => call.Server.GrantMember(call.Caller, call.Id, call.IdOf("userId"), call.Read<GrantBody>().Grant, call.Proof)),
        Prove("PUT /vaults/:id/pins/:subjectId", "PutPin", "Pin", call =>
            call.Read<PinBody>() is var body ? call.Server.PutPin(call.Caller, call.Id, call.IdOf("subjectId"), body.Kind, body.Pin, call.Proof) : null!),
        Do("DELETE /vaults/:id/members/me", call => call.Server.Leave(call.Caller, call.Id)),

        Send("POST /vaults/:id/verifications", "ToUser", "Verification", call => call.Server.CreateVerification(call.Caller, call.Id, ObjectId.Parse(call.Text("userId")))) with { Status = 201 },
        Get("/verifications", "Verifications", call => call.Server.GetVerifications(call.Caller)),
        Get("/verifications/:id", "Verification", call => call.Server.GetVerification(call.Caller, call.Id)),
        Send("POST /verifications/:id/accept", "AcceptVerification", "Verification", call => call.Server.AcceptVerification(call.Caller, call.Id, call.Text("commitment"))),
        Send("POST /verifications/:id/respond", "RoundNonce", "Verification", call =>
            call.Read<RoundNonceBody>() is var body ? call.Server.RespondVerification(call.Caller, call.Id, body.Round, body.Nonce) : null!),
        Send("POST /verifications/:id/reveal", "RoundNonce", "Verification", call =>
            call.Read<RoundNonceBody>() is var body ? call.Server.RevealVerification(call.Caller, call.Id, body.Round, body.Nonce) : null!),
        Prove("POST /verifications/:id/confirm", "RoundPin", "Verification", call =>
            call.Read<RoundPinBody>() is var body ? call.Server.ConfirmVerification(call.Caller, call.Id, body.Round, body.Pin, call.Proof) : null!),
        Send("POST /verifications/:id/restart", null, "Verification", call => call.Server.RestartVerification(call.Caller, call.Id)),
        Send("POST /verifications/:id/decline", null, "Verification", call => call.Server.CloseVerification(call.Caller, call.Id, ApiVerificationStatus.Declined)),
        Send("POST /verifications/:id/cancel", null, "Verification", call => call.Server.CloseVerification(call.Caller, call.Id, ApiVerificationStatus.Cancelled)),
    ];

    /// <summary>The query parameters it takes.</summary>
    internal IReadOnlyList<string> Query { get; init; } = [];

    /// <summary>Without one: <c>409 DEVICE_NOT_REGISTERED</c>.</summary>
    internal bool NeedsDevice { get; init; } = true;

    internal int Status { get; init; } = 200;

    /// <summary>A fixed segment wins over a parameter: <c>/devices/current</c>.</summary>
    internal static Route? Find(string method, string path) => All
        .Where(route => route.Name.StartsWith(method + " ", StringComparison.Ordinal) && route.Matches(path.Split('/')))
        .MinBy(route => route._segments.Count(segment => segment.StartsWith(':')));

    internal IReadOnlyDictionary<string, string> ParametersOf(string path) =>
        _segments.Zip(path.Split('/')).Where(pair => pair.First.StartsWith(':')).ToDictionary(pair => pair.First[1..], pair => pair.Second);

    private bool Matches(string[] path) =>
        path.Length == _segments.Length && _segments.Zip(path).All(pair => pair.First == pair.Second || pair.First.StartsWith(':'));

    private static ApiPrincipalType PrincipalOf(RouteCall call) => call.Parameters["principalType"] switch
    {
        "user" => ApiPrincipalType.User,
        "team" => ApiPrincipalType.Team,
        _ => throw FakeServer.Fail(400, ApiErrorCode.ValidationError),
    };

    private static Route Get<T>(string path, string response, Func<RouteCall, T> work) => Send($"GET {path}", null, response, work);

    private static Route List<T>(string path, string response, Func<RouteCall, IReadOnlyList<T>> work) =>
        Get(path, response, call => new ItemList<T>(work(call)));

    private static Route Send<T>(string name, string? request, string response, Func<RouteCall, T> work) =>
        new(name, false, request, response, call => ApiJson.Encode(work(call)));

    private static Route Prove<T>(string name, string request, string response, Func<RouteCall, T> work) =>
        Send(name, request, response, work) with { IsProven = true };

    private static Route Do(string name, Action<RouteCall> work) => new(name, false, null, null, call =>
    {
        work(call);
        return [];
    });
}
