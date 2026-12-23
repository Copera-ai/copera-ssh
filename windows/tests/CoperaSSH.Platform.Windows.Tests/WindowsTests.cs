using System.Runtime.Versioning;
using CoperaSSH.Crypto;
using Xunit.Abstractions;

namespace CoperaSSH.Platform.Windows.Tests;

/// <summary>Needs Windows; skipped elsewhere.</summary>
[AttributeUsage(AttributeTargets.Method)]
internal sealed class WindowsFactAttribute : FactAttribute
{
    public WindowsFactAttribute() => Skip = OperatingSystem.IsWindows() ? null! : "Needs Windows.";
}

/// <summary>The real DPAPI and, on a PC that has one, the real TPM.</summary>
[SupportedOSPlatform("windows")]
public class WindowsTests(ITestOutputHelper output)
{
    [WindowsFact]
    public void Dpapi_opens_only_the_same_purpose_and_an_intact_box()
    {
        var protector = new DpapiProtector();
        var box = protector.Protect([1, 2, 3], "one");
        Assert.Equal([1, 2, 3], protector.Unprotect(box, "one"));
        Assert.ThrowsAny<System.Security.Cryptography.CryptographicException>(() => protector.Unprotect(box, "two"));
        box[^1] ^= 1;
        Assert.ThrowsAny<System.Security.Cryptography.CryptographicException>(() => protector.Unprotect(box, "one"));
    }

    /// <summary>With a TPM it covers the TPM key, else the software one.</summary>
    [WindowsFact]
    public void A_device_key_survives_a_restart_and_a_sign_out_removes_it()
    {
        var directory = Directory.CreateTempSubdirectory("copera-ssh-tests-").FullName;
        try
        {
            List<string> log = [];
            var store = new WindowsStorage(directory, log.Add).Keys;
            byte[] publicKey;
            using (var key = store.GenerateDeviceKey())
            {
                publicKey = key.PublicKey;
                output.WriteLine(log[^1]);
                Assert.Contains(key is TpmDeviceKey ? "TPM" : "software", log[^1], StringComparison.Ordinal);
                store.SaveDeviceKey(key);
                store.SaveDeviceKey(key); // A second try with the same key must not delete it.
            }

            using (var peer = SoftwareDeviceKey.Generate())
            using (var loaded = new WindowsStorage(directory).Keys.LoadDeviceKey())
            {
                Assert.Equal(publicKey, loaded!.PublicKey);
                byte[] salt = [.. peer.PublicKey, .. publicKey];
                using var mine = loaded.DeriveKey(peer.PublicKey, salt, "info"u8);
                using var theirs = peer.DeriveKey(publicKey, salt, "info"u8);
                Assert.True(mine.ContentEquals(theirs));
            }

            store.DeleteAll();
            Assert.Null(store.LoadDeviceKey());
        }
        finally
        {
            Directory.Delete(directory, recursive: true);
        }
    }
}
