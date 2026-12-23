namespace CoperaSSH.Keys.Tests;

internal static class KeyAssert
{
    internal static void Same(SshPrivateKey expected, SshPrivateKey actual)
    {
        Assert.Equal(expected.Comment, actual.Comment);
        SameSecret(expected, actual);
    }

    /// <summary>For PEM, which has no comment.</summary>
    internal static void SameSecret(SshPrivateKey expected, SshPrivateKey actual)
    {
        Assert.Equal(expected.Algorithm, actual.Algorithm);
        Assert.Equal(expected.PublicKeyBlob.ToArray(), actual.PublicKeyBlob.ToArray());
        Assert.True(expected.PrivateFields.ContentEquals(actual.PrivateFields));
    }

    internal static void Fails(SshKeyError error, Action action) => Assert.Equal(error, Assert.Throws<SshKeyException>(action).Error);

    internal static void Fails(SshKeyError error, string message, Action action)
    {
        var exception = Assert.Throws<SshKeyException>(action);
        Assert.Equal(error, exception.Error);
        Assert.EndsWith(message, exception.Message, StringComparison.Ordinal);
    }

    /// <summary>Parses and decrypts in one go.</summary>
    internal static SshPrivateKey Open(string text, string? passphrase = null)
    {
        using var parsed = ParsedPrivateKey.Parse(text);
        return parsed.Decrypt(passphrase);
    }
}
