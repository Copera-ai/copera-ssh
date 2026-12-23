using System.Text;

namespace CoperaSSH.Ssh;

/// <summary>Text from the server that ends up on screen.</summary>
internal static class LogText
{
    /// <summary>More than anyone reads, less than what slows the window down.</summary>
    internal const int MaxLength = 2000;

    /// <summary>Control characters could hide or forge text; a line break becomes a space. A very long text is cut.</summary>
    internal static string Clean(string? text)
    {
        var clean = new StringBuilder();
        foreach (var rune in (text ?? "").EnumerateRunes())
        {
            if (clean.Length >= MaxLength)
            {
                return clean.Append('…').ToString();
            }

            if (rune.Value is '\n' or '\t')
            {
                clean.Append(' ');
            }
            else if (Rune.GetUnicodeCategory(rune) is not (System.Globalization.UnicodeCategory.Control
                or System.Globalization.UnicodeCategory.Format))
            {
                clean.Append(rune);
            }
        }

        return clean.ToString();
    }
}
