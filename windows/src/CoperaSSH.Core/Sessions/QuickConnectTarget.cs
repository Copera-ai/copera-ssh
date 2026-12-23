using System.Globalization;

namespace CoperaSSH.Core;

/// <summary>A connection typed in the search field: <c>ssh user@host -p 2222</c>, <c>user@host:2222</c>, <c>host</c>.</summary>
public sealed record QuickConnectTarget(string Address, string? Username = null, int? Port = null)
{
    /// <summary><c>user@host:port</c>, the title of a session tab.</summary>
    public string Title =>
        (Username is null ? "" : Username + "@") + Address + (Port is null or EffectiveConfig.DefaultPort ? "" : $":{Port}");

    /// <summary>
    /// <c>null</c> for text that cannot be a host (spaces left over, unknown flags, bad port). Only <c>-p</c> and <c>-l</c>
    /// are understood.
    /// </summary>
    public static QuickConnectTarget? Parse(string text)
    {
        ArgumentNullException.ThrowIfNull(text);
        var tokens = new Queue<string>(text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
        if (tokens.TryPeek(out var first) && first == "ssh")
        {
            tokens.Dequeue();
        }

        string? destination = null, username = null;
        int? port = null;
        while (tokens.TryDequeue(out var token))
        {
            switch (token)
            {
                case "-p" when tokens.TryDequeue(out var value) && ParsePort(value) is { } parsed:
                    port = parsed;
                    break;
                case "-l" when tokens.TryDequeue(out var value):
                    username = value;
                    break;
                case not ['-', ..] when destination is null:
                    destination = token;
                    break;
                default:
                    return null;
            }
        }

        if (destination is null)
        {
            return null;
        }

        var at = destination.LastIndexOf('@');
        if (at == 0)
        {
            return null;
        }

        // A second -, as in user@-oOption, is never a host name.
        return SplitPort(destination[(at + 1)..]) is ({ Length: > 0 } address, var ownPort) && address[0] != '-' && !address.Contains('/')
            ? new QuickConnectTarget(address, username ?? (at > 0 ? destination[..at] : null), port ?? ownPort)
            : null;
    }

    /// <summary>Splits <c>host:port</c> and <c>[v6]:port</c>; a bare IPv6 literal keeps its colons.</summary>
    private static (string Address, int? Port)? SplitPort(string host)
    {
        string address, rest;
        if (host.StartsWith('['))
        {
            var close = host.IndexOf(']', StringComparison.Ordinal);
            if (close < 0)
            {
                return null;
            }

            (address, rest) = (host[1..close], host[(close + 1)..]);
        }
        else if (host.Count(character => character == ':') == 1)
        {
            var colon = host.IndexOf(':', StringComparison.Ordinal);
            (address, rest) = (host[..colon], host[colon..]);
        }
        else
        {
            return (host, null);
        }

        if (rest.Length == 0)
        {
            return (address, null);
        }

        return rest[0] == ':' && ParsePort(rest[1..]) is { } port ? (address, port) : null;
    }

    private static int? ParsePort(string text) =>
        int.TryParse(text, NumberStyles.None, CultureInfo.InvariantCulture, out var port)
        && port is >= EffectiveConfig.MinPort and <= EffectiveConfig.MaxPort
            ? port
            : null;
}
