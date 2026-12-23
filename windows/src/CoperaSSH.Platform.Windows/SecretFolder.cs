using System.Security.Cryptography;
using CoperaSSH.Crypto;

namespace CoperaSSH.Platform.Windows;

/// <summary>A folder with one protected file per secret. A write replaces the file whole or not at all.</summary>
internal sealed class SecretFolder(string directory, ISecretProtector protector)
{
    /// <summary>
    /// An antivirus or the search index may hold a file for a moment. About a second in all: a new refresh token that is not
    /// saved costs the sign-in.
    /// </summary>
    private const int MaxAttempts = 10;

    private static readonly TimeSpan RetryDelay = TimeSpan.FromMilliseconds(20);

    /// <summary><c>null</c> only when there is no such secret.</summary>
    /// <exception cref="SecretStoreException">It is there and does not open.</exception>
    internal SecretBytes? Read(string name)
    {
        try
        {
            var box = Retry(() => File.Exists(PathOf(name)) ? File.ReadAllBytes(PathOf(name)) : null);
            return box is null ? null : SecretBytes.Consume(protector.Unprotect(box, PurposeOf(name)));
        }
        catch (Exception exception) when (IsFailure(exception))
        {
            throw Unusable(name, exception);
        }
    }

    internal void Write(string name, ReadOnlySpan<byte> secret)
    {
        var path = PathOf(name);
        var temporary = $"{path}.{Guid.NewGuid():N}.tmp";
        try
        {
            var box = protector.Protect(secret, PurposeOf(name));
            Directory.CreateDirectory(directory);
            using (var file = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                file.Write(box);
                file.Flush(flushToDisk: true);
            }

            Retry(() =>
            {
                File.Move(temporary, path, overwrite: true);
                return true;
            });
        }
        catch (Exception exception) when (IsFailure(exception))
        {
            TryDelete(temporary);
            throw Unusable(name, exception);
        }
    }

    internal void Delete(string name)
    {
        try
        {
            Retry(() =>
            {
                if (File.Exists(PathOf(name)))
                {
                    File.Delete(PathOf(name));
                }

                return true;
            });
        }
        catch (Exception exception) when (IsFailure(exception))
        {
            throw Unusable(name, exception);
        }
    }

    private static SecretStoreException Unusable(string name, Exception exception) => new($"{name}: {exception.GetType().Name}", exception);

    private static bool IsFailure(Exception exception) => exception is IOException or UnauthorizedAccessException or CryptographicException;

    private static T Retry<T>(Func<T> work)
    {
        for (var attempt = 1; ; attempt++)
        {
            try
            {
                return work();
            }
            catch (Exception exception) when (attempt < MaxAttempts && exception is IOException or UnauthorizedAccessException)
            {
                Thread.Sleep(RetryDelay * attempt);
            }
        }
    }

    private static void TryDelete(string path)
    {
        try
        {
            File.Delete(path);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            // Only a protected copy is left behind.
        }
    }

    /// <summary>A protocol constant, not branding: renaming it loses what is stored.</summary>
    private static string PurposeOf(string name) => $"{Protocol.KeyStoreName}/{name}";

    private string PathOf(string name) => Path.Combine(directory, name + ".bin");
}
