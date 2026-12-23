using System.IO.Compression;
using System.Reflection.Metadata;
using System.Reflection.PortableExecutable;
using System.Security.Cryptography;
using CoperaSSH.Updates;
using Org.BouncyCastle.Math.EC.Rfc8032;

// Used by windows/scripts/*.sh through feed_tool in lib.sh. The real private key never comes near it: Sparkle's sign_update
// reads that one from the keychain. test-key and test-sign are for tests and rehearsals.
try
{
    switch (args)
    {
        case ["release-key"]:
            Console.WriteLine(UpdateKey.Release);
            return 0;

        // The JSON of a signed feed, exactly the signed bytes, once the app itself would accept it.
        case ["read", var file, var publicKey, var channel]:
            var bytes = File.ReadAllBytes(file);
            _ = SignedFeed.Read(bytes, publicKey, channel);
            using (var output = Console.OpenStandardOutput())
            {
                output.Write(SignedFeed.Verified(bytes, publicKey).Span);
            }

            return 0;

        case ["contents", var package]:
            using (var stream = File.OpenRead(package))
            {
                Console.WriteLine(PackageContents.Digest(stream));
            }

            return 0;

        // The public key that an app trusts, from its package or its CoperaSSH.Updates.dll. Read from the metadata: nothing runs.
        case ["app-key", var path]:
            Console.WriteLine(path.EndsWith(".dll", StringComparison.Ordinal) ? TrustedKey(File.ReadAllBytes(path)) : TrustedKey(Library(path)));
            return 0;

        // Writes a new private key and prints the public one.
        case ["test-key", var file]:
            var secret = RandomNumberGenerator.GetBytes(Ed25519.SecretKeySize);
            var open = new byte[Ed25519.PublicKeySize];
            Ed25519.GeneratePublicKey(secret, 0, open, 0);
            File.WriteAllText(file, Convert.ToBase64String(secret));
            Console.WriteLine(Convert.ToBase64String(open));
            return 0;

        case ["test-public", var file]:
            var known = new byte[Ed25519.PublicKeySize];
            Ed25519.GeneratePublicKey(Convert.FromBase64String(File.ReadAllText(file)), 0, known, 0);
            Console.WriteLine(Convert.ToBase64String(known));
            return 0;

        case ["test-sign", var keyFile, var file]:
            var message = File.ReadAllBytes(file);
            var signature = new byte[Ed25519.SignatureSize];
            Ed25519.Sign(Convert.FromBase64String(File.ReadAllText(keyFile)), 0, message, 0, message.Length, signature, 0);
            Console.WriteLine(Convert.ToBase64String(signature));
            return 0;

        default:
            Console.Error.WriteLine("usage: release-key | read <file> <public key> <channel> | contents <nupkg> | app-key <nupkg or dll> | test-key <new file> | test-public <key file> | test-sign <key file> <file>");
            return 2;
    }
}
catch (Exception error) when (error is IOException or UpdateRejectedException or FeedNotTrustedException or FeedTooNewException or BadImageFormatException)
{
    Console.Error.WriteLine($"error: {error.Message}");
    return 1;
}

static byte[] Library(string package)
{
    using var zip = ZipFile.OpenRead(package);
    var entry = zip.GetEntry("lib/app/CoperaSSH.Updates.dll") ?? throw new UpdateRejectedException("The package has no CoperaSSH.Updates.dll.");
    using var content = entry.Open();
    var copy = new MemoryStream();
    content.CopyTo(copy);
    return copy.ToArray();
}

static string TrustedKey(byte[] library)
{
    using var program = new PEReader(new MemoryStream(library));
    var metadata = program.GetMetadataReader();
    var type = metadata.TypeDefinitions.Select(metadata.GetTypeDefinition)
        .Single(t => metadata.GetString(t.Name) == nameof(UpdateKey) && metadata.GetString(t.Namespace) == typeof(UpdateKey).Namespace);
    var field = type.GetFields().Select(metadata.GetFieldDefinition).Single(f => metadata.GetString(f.Name) == nameof(UpdateKey.Current));
    var value = metadata.GetBlobReader(metadata.GetConstant(field.GetDefaultValue()).Value);
    return value.ReadUTF16(value.Length);
}
