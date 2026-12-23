using System.Globalization;
using CoperaSSH.Api;

namespace CoperaSSH.Desktop;

/// <summary>Command line of the app. Unknown arguments are ignored: a link or a shell may add its own.</summary>
public sealed record LaunchOptions
{
    private const int MaxProfileLength = 32;

    /// <summary>
    /// <c>--profile name</c>: a separate data folder, so a test never touches real data. Letters, digits and dashes.
    /// </summary>
    public string? Profile { get; init; }

    /// <summary><c>--demo</c>: invented data in memory; nothing reaches the disk but the window settings.</summary>
    public bool IsDemo { get; init; }

    /// <summary><c>--theme light|dark</c>: wins over the setting, for this run.</summary>
    public AppTheme? Theme { get; init; }

    /// <summary><c>--size 1280x800</c>, before scaling.</summary>
    public (int Width, int Height)? WindowSize { get; init; }

    /// <summary><c>--known-hosts file</c>: read by Known Hosts › Import instead of the user's own file.</summary>
    public string? KnownHostsFile { get; init; }

    /// <summary>
    /// <c>--api origin</c>, for tests and only with <c>--profile</c>: one of the two servers of Copera, or one on this PC. The
    /// sign-in of the real data never goes anywhere else.
    /// </summary>
    public ApiConfiguration? Server { get; init; }

    /// <exception cref="ArgumentException">
    /// A <c>--profile</c> or an <c>--api</c> that cannot be used. Falling back to the real data would defeat their purpose.
    /// </exception>
    public static LaunchOptions Parse(IReadOnlyList<string> arguments)
    {
        ArgumentNullException.ThrowIfNull(arguments);
        var options = new LaunchOptions();
        for (var index = 0; index < arguments.Count; index++)
        {
            string? Value() => index + 1 < arguments.Count ? arguments[++index] : null;
            options = arguments[index] switch
            {
                "--profile" => options with { Profile = ProfileName(Value()) },
                "--demo" => options with { IsDemo = true },
                "--theme" => options with { Theme = Enum.TryParse<AppTheme>(Value(), ignoreCase: true, out var theme) ? theme : null },
                "--size" => options with { WindowSize = Size(Value()) },
                "--known-hosts" => options with { KnownHostsFile = Value() },
                "--api" => options with { Server = ServerAt(Value()) },
                _ => options,
            };
        }

        return options is { Server: not null, Profile: null } ? throw new ArgumentException("--api needs --profile") : options;
    }

    private static string ProfileName(string? name) =>
        name is { Length: > 0 and <= MaxProfileLength } && name.All(character => char.IsAsciiLetterOrDigit(character) || character == '-')
            ? name
            : throw new ArgumentException("--profile needs a name of letters, digits and dashes");

    private static ApiConfiguration ServerAt(string? origin)
    {
        var server = new ApiConfiguration(origin);
        return server == ApiConfiguration.Production || server == ApiConfiguration.Development
            || (server.Origin is not null && new Uri(server.Origin).IsLoopback)
                ? server
                : throw new ArgumentException("--api needs a server of Copera or one on this PC");
    }

    private static (int Width, int Height)? Size(string? text) =>
        text?.Split('x') is [var width, var height]
        && int.TryParse(width, NumberStyles.None, CultureInfo.InvariantCulture, out var w)
        && int.TryParse(height, NumberStyles.None, CultureInfo.InvariantCulture, out var h)
            ? (w, h)
            : null;
}
