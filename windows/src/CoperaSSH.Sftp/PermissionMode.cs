using System.Globalization;

namespace CoperaSSH.Sftp;

public enum PermissionScope
{
    Owner,
    Group,
    Others,
}

[Flags]
public enum PermissionBits
{
    None = 0,
    Execute = 1,
    Write = 2,
    Read = 4,
}

/// <summary>POSIX permission bits (<c>0o7777</c>): the check boxes and the octal field of Edit Permissions.</summary>
public readonly record struct PermissionMode
{
    private const int SetUidBit = 0b100_000_000_000;
    private const int SetGidBit = 0b010_000_000_000;
    private const int StickyBit = 0b001_000_000_000;

    public PermissionMode(int bits) => Bits = bits & 0b111_111_111_111;

    public int Bits { get; }

    public bool SetUid => (Bits & SetUidBit) != 0;

    public bool SetGid => (Bits & SetGidBit) != 0;

    public bool Sticky => (Bits & StickyBit) != 0;

    /// <summary><c>755</c>, or <c>4755</c> when a special bit is set.</summary>
    public string Octal => Convert.ToString(Bits, 8).PadLeft(3, '0');

    /// <summary><c>rwxr-xr-x</c>, with <c>s</c>, <c>S</c>, <c>t</c> and <c>T</c> for the special bits.</summary>
    public string Symbolic =>
        Letters(PermissionScope.Owner, SetUid, 's') + Letters(PermissionScope.Group, SetGid, 's') + Letters(PermissionScope.Others, Sticky, 't');

    /// <summary>Three or four octal digits (<c>644</c>, <c>0644</c>, <c>2775</c>); <c>null</c> otherwise.</summary>
    public static PermissionMode? ParseOctal(string text)
    {
        ArgumentNullException.ThrowIfNull(text);
        var digits = text.Trim();
        return digits.Length is 3 or 4 && digits.All(digit => digit is >= '0' and <= '7')
            ? new PermissionMode(Convert.ToInt32(digits, 8))
            : null;
    }

    public bool Has(PermissionScope scope, PermissionBits bit) => ((PermissionBits)(Bits >> Shift(scope)) & bit) == bit;

    /// <summary>The same mode with one check box changed.</summary>
    public PermissionMode With(PermissionScope scope, PermissionBits bit, bool on) => Change((int)bit << Shift(scope), on);

    public PermissionMode WithSetUid(bool on) => Change(SetUidBit, on);

    public PermissionMode WithSetGid(bool on) => Change(SetGidBit, on);

    public PermissionMode WithSticky(bool on) => Change(StickyBit, on);

    public override string ToString() => Octal;

    /// <summary>The octal digits read as a decimal number, the form SSH.NET takes.</summary>
    internal short ToDecimalDigits() => short.Parse(Octal, CultureInfo.InvariantCulture);

    private static int Shift(PermissionScope scope) => scope switch
    {
        PermissionScope.Owner => 6,
        PermissionScope.Group => 3,
        _ => 0,
    };

    private PermissionMode Change(int bits, bool on) => new(on ? Bits | bits : Bits & ~bits);

    private string Letters(PermissionScope scope, bool special, char letter)
    {
        var execute = Has(scope, PermissionBits.Execute);
        var last = (special, execute) switch
        {
            (true, true) => letter,
            (true, false) => char.ToUpperInvariant(letter),
            (false, true) => 'x',
            _ => '-',
        };
        return $"{(Has(scope, PermissionBits.Read) ? 'r' : '-')}{(Has(scope, PermissionBits.Write) ? 'w' : '-')}{last}";
    }
}
