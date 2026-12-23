using System.Globalization;
using System.Numerics;
using System.Security.Cryptography;

namespace CoperaSSH.Crypto;

/// <summary>P-256 public keys as 65-byte uncompressed SEC1 points, <c>0x04 ‖ x ‖ y</c> (docs/E2E.md §2).</summary>
public static class P256PublicKey
{
    private const int CoordinateSize = 32;

    private static readonly BigInteger P = Hex("FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF");
    private static readonly BigInteger B = Hex("5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B");

    /// <summary>Checks length, prefix and that the point is on the curve; returns a copy. Otherwise <c>invalid-input</c>.</summary>
    public static byte[] Validate(ReadOnlySpan<byte> publicKey) =>
        IsValid(publicKey) ? publicKey.ToArray() : throw VaultCryptoException.InvalidInput("invalid P-256 public key");

    /// <summary>
    /// The curve equation is checked here rather than left to the platform, so Windows and macOS reject the same points.
    /// The values are public, so the arithmetic need not be constant-time.
    /// </summary>
    public static bool IsValid(ReadOnlySpan<byte> publicKey)
    {
        if (publicKey.Length != Protocol.PublicKeySize || publicKey[0] != 0x04)
        {
            return false;
        }

        var x = new BigInteger(publicKey.Slice(1, CoordinateSize), isUnsigned: true, isBigEndian: true);
        var y = new BigInteger(publicKey[(1 + CoordinateSize)..], isUnsigned: true, isBigEndian: true);
        // y² = x³ − 3x + b (mod p)
        return x < P && y < P && ((y * y) - (((x * x) - 3) * x) - B) % P == 0;
    }

    internal static ECPoint ToPoint(ReadOnlySpan<byte> publicKey) => new()
    {
        X = publicKey.Slice(1, CoordinateSize).ToArray(),
        Y = publicKey[(1 + CoordinateSize)..].ToArray(),
    };

    internal static byte[] FromPoint(ECPoint point) => [0x04, .. point.X!, .. point.Y!];

    private static BigInteger Hex(string digits) =>
        BigInteger.Parse("0" + digits, NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture);
}
