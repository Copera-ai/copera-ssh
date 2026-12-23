using System.Globalization;
using System.Net;
using System.Text.Json;
using CoperaSSH.Crypto;
using static CoperaSSH.Api.Tests.FakeCopera;

namespace CoperaSSH.Api.Tests;

public sealed class RequestTests : IDisposable
{
    private const string UserId = "0123456789abcdef01234567";
    private const string VaultId = "aaaaaaaaaaaaaaaaaaaaaaaa";
    private const string DeviceId = "dddddddddddddddddddddddd";

    private const string Device =
        $$"""{"id":"{{DeviceId}}","name":"PC","platform":"windows","appVersion":"1.2.3","lastSeenAt":"t","createdAt":"t","current":true,"hasGrant":false,"signedIn":true,"future":1}""";

    private const string VaultJson =
        $$"""
        {"id":"{{VaultId}}","name":"P","kind":"personal","ownerId":"{{UserId}}","keyVersion":1,"changeSeq":0,"rotationPending":false,
        "memberCount":1,"pendingCount":0,"createdAt":"t","updatedAt":"t","me":{"userId":"{{UserId}}","name":"A","email":"a@example.test",
        "role":"owner","state":"active","sources":[],"identityPublicKey":null,"joinedAt":"t","grantedAt":null,"grant":null,"pin":null} }
        """;

    private static readonly ObjectId Vault = ObjectId.Parse(VaultId);
    private static readonly ObjectId User = ObjectId.Parse(UserId);
    private static readonly ItemId Item = ItemId.NewId();

    private static readonly string Envelope =
        $$"""{"id":"{{Item}}","vaultId":"{{VaultId}}","rev":2,"seq":5,"keyVersion":1,"blob":null,"deleted":true,"updatedAt":"t"}""";

    private readonly FakeCopera _server = new(request => (request.Method, request.Path) switch
    {
        ("GET", "/session") => Json(Session),
        ("POST", "/devices") => Json(Device, HttpStatusCode.Created),
        ("GET", "/devices") => Json($$"""{"items":[{{Device}}]}"""),
        ("POST", "/devices/sign-out-others") => Json("""{"revoked":3}"""),
        ("POST", "/vaults") or ("GET", $"/vaults/{VaultId}") => Json(VaultJson),
        ("GET", "/vaults") => Json($$"""{"items":[{{VaultJson}}]}"""),
        ("DELETE", $"/vaults/{VaultId}") or ("DELETE", $"/devices/{DeviceId}") => new HttpResponseMessage(HttpStatusCode.NoContent),
        ("GET", $"/vaults/{VaultId}/changes") => Json($$"""{"items":[{{Envelope}}],"cursor":5,"hasMore":false}"""),
        ("DELETE", _) => Json(Envelope),
        ("POST", $"/vaults/{VaultId}/items/batch") => Json($$"""{"changeSeq":6,"items":[{{Envelope}}]}"""),
        ("GET", "/directory/members") => Json("""{"items":[],"nextCursor":null}"""),
        _ => Error(400, "NOT_FOUND"),
    });

    public void Dispose() => _server.Dispose();

    private ApiClient Client => _server.Client(new InMemoryTokenStore(Tokens()));

    [Fact]
    public async Task A_device_is_bound_as_windows_with_the_hint_when_there_is_one()
    {
        var device = await Client.BindDeviceAsync(new ApiBindDeviceRequest("PC", "1.2.3", User));
        Assert.Equal((DeviceId, ApiPlatform.Windows, "1.2.3"), (device.Id.ToString(), device.Platform, device.AppVersion));
        await Client.BindDeviceAsync(new ApiBindDeviceRequest("PC"));
        var bodies = _server.To("/devices").Select(request => request.Body).ToList();
        Assert.Equal($$"""{"name":"PC","appVersion":"1.2.3","deviceId":"{{UserId}}","platform":"windows"}""", bodies[0]);
        Assert.Equal("""{"name":"PC","platform":"windows"}""", bodies[1]);
        Assert.All(_server.Requests, request =>
        {
            Assert.StartsWith(Origin + "/public/v1/ssh/", request.Url.AbsoluteUri, StringComparison.Ordinal);
            Assert.Equal(("a1", "application/json"), (request.Bearer, request.Accept));
        });
    }

    [Fact]
    public async Task The_key_proof_goes_only_on_the_routes_that_ask_for_it()
    {
        var grant = new ApiVaultGrant(User, 1, User, "E", "W");
        await Client.CreateVaultAsync(new ApiCreateVaultRequest(Vault, "P", ApiVaultKind.Personal, grant), "proof");
        await Client.DeleteVaultAsync(Vault, "proof");
        await Client.GetVaultsAsync();
        await Client.GetVaultAsync(Vault);
        Assert.Equal(["proof", "proof", null, null], _server.Requests.Select(request => request.Proof));
        var body = _server.Requests[0].Json;
        Assert.Equal("personal", body.GetProperty("kind").GetString());
        Assert.Equal(1, body.GetProperty("grant").GetProperty("keyVersion").GetInt32());
    }

    [Fact]
    public async Task Empty_answers_and_a_missing_bundle()
    {
        await Client.DeleteDeviceAsync(ObjectId.Parse(DeviceId));
        await Client.SignOutOtherDevicesAsync();
        Assert.Null(await Client.GetKeyBundleAsync());
    }

    [Fact]
    public async Task Changes_send_the_cursor_and_the_limit()
    {
        var page = await Client.GetChangesAsync(Vault, 42, 100);
        Assert.Equal((5, null), (page.Cursor, page.Items[0].Blob));
        await Client.GetChangesAsync(Vault, 0);
        Assert.Equal(["?cursor=42&limit=100", "?cursor=0"], _server.Requests.Select(request => request.Url.Query));
    }

    [Fact]
    public async Task A_search_is_escaped_so_that_a_plus_stays_a_plus()
    {
        await Client.GetDirectoryMembersAsync("a+b c&d", limit: 5);
        Assert.Equal("?query=a%2Bb%20c%26d&limit=5", _server.Requests[0].Url.Query);
    }

    [Fact]
    public async Task Deletes_carry_the_base_rev_and_batches_write_null_blobs_out()
    {
        await Client.DeleteItemAsync(Vault, Item, 2);
        var other = ItemId.NewId();
        await Client.BatchAsync(Vault, new ApiBatchRequest(1, [new(Item, 2, null, true), new(other, 0, "B", false)]));
        Assert.Equal("""{"baseRev":2}""", _server.Requests[0].Body);
        Assert.Equal(
            $$"""{"keyVersion":1,"ops":[{"id":"{{Item}}","baseRev":2,"blob":null,"deleted":true},{"id":"{{other}}","baseRev":0,"blob":"B","deleted":false}]}""",
            _server.Requests[1].Body);
    }

    [Fact]
    public async Task Error_fields_are_read_one_by_one()
    {
        var conflict = await Fails(() => Error(409, "VERSION_CONFLICT", ""","rev":4,"conflicts":[{"id":"i1","rev":3},7],"teamIds":"x" """));
        Assert.Equal((409, ApiErrorCode.VersionConflict, 4L), (conflict.Status, conflict.Code, conflict.Rev));
        Assert.Equal([new ApiRevConflict("i1", 3)], conflict.Conflicts);
        Assert.Empty(conflict.TeamIds);
        var team = await Fails(() => Error(409, "TEAM_MEMBER", $$""","teamIds":["{{VaultId}}"]"""));
        Assert.Equal([Vault], team.TeamIds);
        Assert.Equal(7, (await Fails(() => Error(409, "KEY_VERSION_MISMATCH", ""","keyVersion":7"""))).KeyVersion);
        var unknown = await Fails(() => Error(418, "BRAND_NEW_CODE"));
        Assert.Equal((418, ApiErrorCode.Unknown, "m"), (unknown.Status, unknown.Code, unknown.Message));
        var html = await Fails(() => Json("<html>", HttpStatusCode.BadGateway));
        Assert.Equal("The server returned an error (502).", html.Message);
        Assert.Equal(ApiErrorCode.ValidationError, (await Fails(() => Json("""{"message":["a"],"code":"VALIDATION_ERROR"}""", HttpStatusCode.BadRequest))).Code);
    }

    [Fact]
    public async Task Retry_after_in_seconds_or_as_a_date()
    {
        async Task<TimeSpan?> RetryAfter(string value) => (await Fails(() =>
        {
            var response = Error(429, "RATE_LIMITED");
            response.Headers.TryAddWithoutValidation("Retry-After", value);
            return response;
        })).RetryAfter;

        Assert.Equal(TimeSpan.FromSeconds(7), await RetryAfter("7"));
        Assert.Equal(TimeSpan.FromMinutes(1), await RetryAfter(FixedTime.Start.AddMinutes(1).ToString("r", CultureInfo.InvariantCulture)));
        Assert.Equal(TimeSpan.Zero, await RetryAfter(FixedTime.Start.AddMinutes(-1).ToString("r", CultureInfo.InvariantCulture)));
        Assert.Null(await RetryAfter("soon"));
    }

    [Fact]
    public async Task Redirects_are_errors()
    {
        var redirect = new HttpResponseMessage(HttpStatusCode.Redirect) { Headers = { Location = new Uri("https://evil.test/") } };
        Assert.Equal(302, (await Fails(() => redirect)).Status);
    }

    [Fact]
    public async Task Failures_without_an_answer_say_which_kind()
    {
        async Task<ApiClientError> Failure(ApiClient client) =>
            (await Assert.ThrowsAsync<ApiClientException>(() => client.GetSessionAsync())).Error;

        Assert.Equal(ApiClientError.NotSignedIn, await Failure(_server.Client(new InMemoryTokenStore())));
        Assert.Equal(ApiClientError.NotConfigured, await Failure(new ApiClient(new ApiConfiguration(null), new InMemoryTokenStore(Tokens()))));
        Assert.Empty(_server.Requests);
        using var offline = new FakeCopera(HttpResponseMessage (_) => throw new HttpRequestException("offline"));
        Assert.Equal(ApiClientError.Transport, await Failure(offline.Client(new InMemoryTokenStore(Tokens()))));
        using var garbage = new FakeCopera(_ => Json("""{"userId":"nope"}"""));
        Assert.Equal(ApiClientError.InvalidResponse, await Failure(garbage.Client(new InMemoryTokenStore(Tokens()))));
    }

    [Fact]
    public void Values_from_a_newer_server_read_as_unknown()
    {
        ApiPlatform Platform(string name) =>
            ApiJson.Decode<ApiDevice>(System.Text.Encoding.UTF8.GetBytes(Device.Replace("windows", name, StringComparison.Ordinal))).Platform;

        Assert.Equal([ApiPlatform.Macos, ApiPlatform.Unknown], new[] { "macos", "linux" }.Select(Platform));
        Assert.Throws<JsonException>(() => ApiJson.Decode<ApiSession>("{}"u8));
    }

    [Theory]
    [InlineData("https://api.copera.ai/", "https://api.copera.ai")]
    [InlineData("http://127.0.0.1:8081", "http://127.0.0.1:8081")]
    [InlineData("http://[::1]:8081", "http://[::1]:8081")]
    [InlineData("http://api.copera.ai", null)]
    [InlineData("https://api.copera.ai/api", null)]
    [InlineData("https://u:p@api.copera.ai", null)]
    [InlineData("https://api.copera.ai?x=1", null)]
    [InlineData("https://api.copera.ai#f", null)]
    [InlineData("ftp://api.copera.ai", null)]
    [InlineData("", null)]
    public void Only_a_safe_origin_configures_the_client(string origin, string? expected) =>
        Assert.Equal(expected, new ApiConfiguration(origin).Origin);

    private static async Task<ApiException> Fails(Func<HttpResponseMessage> answer)
    {
        using var server = new FakeCopera(_ => answer());
        using var client = server.Client(new InMemoryTokenStore(Tokens(expiresAt: FixedTime.Start.AddHours(1))), new FixedTime(FixedTime.Start));
        return await Assert.ThrowsAsync<ApiException>(() => client.GetVaultsAsync());
    }
}
