using System.Net;
using CoperaSSH.Api;
using CoperaSSH.Core;

namespace CoperaSSH.Sync.Tests;

/// <summary>An app with the real <see cref="ApiClient"/>. Only its waits between event streams are shorter.</summary>
internal sealed class HttpDevice : AppDevice
{
    private readonly Browser _browser;

    internal HttpDevice(HttpCopera copera, string email)
        : this(new ApiClient(
            new ApiConfiguration(copera.Origin), new InMemoryTokenStore(), ApiClient.CreateHandler(),
            new EventTiming { InitialBackoff = TimeSpan.FromMilliseconds(20), MaxBackoff = TimeSpan.FromMilliseconds(100) }, TimeProvider.System), email)
    {
    }

    private HttpDevice(ApiClient api, string email)
        : base(api) => (Api, _browser) = (api, new Browser(email));

    internal ApiClient Api { get; }

    /// <summary>The <c>X-Key-Proof</c> of the account.</summary>
    internal string Proof
    {
        get
        {
            using var key = KeyStore.LoadAccountKey()!.AccountKey;
            return key.OwnerProofHeader;
        }
    }

    /// <summary>What the browser showed at the end.</summary>
    internal Task<HttpStatusCode> LastPage => _browser.Page;

    internal static async Task<HttpDevice> SetUpAsync(HttpCopera copera, string email)
    {
        var device = new HttpDevice(copera, email);
        await Harness.SetUpAsync(device);
        return device;
    }

    /// <summary>One member with two devices, both listening to the events.</summary>
    internal static async Task<(HttpDevice First, HttpDevice Second, Vault Vault)> TwoDevicesAsync(HttpCopera copera)
    {
        var first = new HttpDevice(copera, "alice@example.com");
        var recoveryKey = await Harness.SetUpAsync(first);
        var second = new HttpDevice(copera, "alice@example.com");
        await second.SignInAsync();
        await second.Session.RecoverAsync(recoveryKey);
        await second.SyncAsync();
        await Harness.UntilAsync(() => copera.OpenStreams == 2);
        return (first, second, await first.VaultAsync());
    }

    internal override Task SignInAsync() => Session.SignInAsync(_browser);

    public override async ValueTask DisposeAsync()
    {
        await base.DisposeAsync();
        Api.Dispose();
    }

    /// <summary>Follows the redirects from the consent page to the app, as a browser does.</summary>
    internal sealed class Browser(string email) : IBrowserLauncher
    {
        internal Task<HttpStatusCode> Page { get; private set; } = Task.FromResult(HttpStatusCode.NotFound);

        public Task<bool> OpenAsync(Uri url)
        {
            Page = Task.Run(async () =>
            {
                using var http = new HttpClient { DefaultRequestHeaders = { { HttpCopera.PersonHeader, email } } };
                using var response = await http.GetAsync(url);
                return response.StatusCode;
            });
            return Task.FromResult(true);
        }
    }
}
