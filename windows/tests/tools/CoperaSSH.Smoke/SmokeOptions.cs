using CoperaSSH.Api;

namespace CoperaSSH.Smoke;

/// <summary>The command line. <see cref="Parse"/> throws a <see cref="FormatException"/> whose message says what is wrong.</summary>
/// <param name="Configuration">One of the two Coperas, or a server on this computer.</param>
/// <param name="DataFolder">Full path, used by this program only.</param>
/// <param name="ShowsLink">Print the sign-in link instead of opening the default browser.</param>
internal sealed record SmokeOptions(ApiConfiguration Configuration, string DataFolder, bool ShowsLink)
{
    internal const string Usage = """
        usage: CoperaSSH.Smoke --origin <dev|production|http://127.0.0.1:port> --data <folder> [--show-link]

          --origin      the Copera to use. No other address is accepted.
          --data        a folder for this program only, new or from an earlier run
          --show-link   print the sign-in link, to open it in another browser on this computer
        """;

    internal bool IsProduction => Configuration == ApiConfiguration.Production;

    internal static SmokeOptions Parse(IReadOnlyList<string> arguments)
    {
        string? origin = null, data = null;
        var showsLink = false;
        for (var index = 0; index < arguments.Count; index++)
        {
            switch (arguments[index])
            {
                case "--origin":
                    origin = ValueAfter(ref index);
                    break;
                case "--data":
                    data = ValueAfter(ref index);
                    break;
                case "--show-link":
                    showsLink = true;
                    break;
                default:
                    throw new FormatException("There is an argument this program does not know.");
            }
        }

        return new SmokeOptions(
            ParseOrigin(origin ?? throw new FormatException("--origin is missing.")),
            Path.GetFullPath(data ?? throw new FormatException("--data is missing.")), showsLink);

        string ValueAfter(ref int index) =>
            ++index < arguments.Count ? arguments[index] : throw new FormatException($"{arguments[index - 1]} needs a value.");
    }

    private static ApiConfiguration ParseOrigin(string text)
    {
        if (text is "dev" or "production")
        {
            return text == "dev" ? ApiConfiguration.Development : ApiConfiguration.Production;
        }

        // ApiConfiguration takes any https origin; over http it takes this computer only.
        var configuration = new ApiConfiguration(text);
        var isKnown = configuration == ApiConfiguration.Development || configuration == ApiConfiguration.Production
            || configuration.Origin?.StartsWith("http://", StringComparison.Ordinal) == true;
        return isKnown ? configuration : throw new FormatException("--origin is not one of the Coperas, nor a server on this computer.");
    }
}
