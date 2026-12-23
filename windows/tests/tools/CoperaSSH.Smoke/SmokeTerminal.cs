using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace CoperaSSH.Smoke;

/// <summary>What the run says and asks. Only <see cref="ConfirmRecoveryKey"/> is ever given a secret to show.</summary>
internal interface ISmokeTerminal
{
    void Line(string text);

    /// <summary>What is typed or pasted does not show.</summary>
    string AskSecret(string question);

    /// <summary>Shows a new recovery key until it is kept, then asks for some of its groups.</summary>
    IReadOnlyDictionary<int, string> ConfirmRecoveryKey(string recoveryKey, IReadOnlyList<int> groups);
}

/// <summary>
/// The console of a person. A new recovery key goes to the alternate screen, which leaves nothing in the scrollback, and nothing
/// works redirected: it would end up in a file or in the output of another program.
/// </summary>
internal sealed class SmokeTerminal(CancellationToken cancellationToken) : ISmokeTerminal
{
    private const string EnterAlternateScreen = "\e[?1049h\e[H";
    private const string LeaveAlternateScreen = "\e[?1049l";

    // <termios.h> and <poll.h> of macOS, the same on both processors.
    private const int StandardInput = 0;
    private const int SettingsSize = 72;
    private const int LocalFlagsOffset = 24;
    private const byte EchoFlag = 0x08;
    private const int FlushInput = 2;
    private const short Readable = 1;

    private readonly Lock _gate = new();

    internal static bool IsInteractive => !Console.IsInputRedirected && !Console.IsOutputRedirected && !Console.IsErrorRedirected;

    public void Line(string text)
    {
        lock (_gate)
        {
            Console.WriteLine(text);
        }
    }

    /// <summary>Before the run, in the open.</summary>
    internal static string Ask(string question)
    {
        Console.Write(question + " ");
        return Console.ReadLine()?.Trim() ?? "";
    }

    public string AskSecret(string question) => ReadSecret(question);

    public IReadOnlyDictionary<int, string> ConfirmRecoveryKey(string recoveryKey, IReadOnlyList<int> groups)
    {
        // Held to the end, so that no other line lands on this screen or makes the key scroll.
        lock (_gate)
        {
            Console.Write(EnterAlternateScreen);
            try
            {
                Console.Clear();
                Console.WriteLine("New recovery key of this account. Keep it in your password manager: it is not shown again.");
                Console.WriteLine();
                Console.WriteLine(recoveryKey);
                Console.WriteLine();
                ReadSecret("Press Enter when it is kept.");
                Console.Clear();
                return groups.ToDictionary(index => index, index => ReadSecret($"Group {index + 1} of the recovery key:"));
            }
            finally
            {
                Console.Clear();
                Console.Write(LeaveAlternateScreen);
            }
        }
    }

    /// <summary>One line that never shows, not even what is typed ahead or pasted at once.</summary>
    private string ReadSecret(string question)
    {
        lock (_gate)
        {
            if (!OperatingSystem.IsWindows())
            {
                return ReadHiddenLine(question);
            }

            Console.Write(question + " ");
            var text = new StringBuilder();
            while (true)
            {
                while (!Console.KeyAvailable)
                {
                    cancellationToken.ThrowIfCancellationRequested(); // Ctrl+C does not end a blocking read.
                    Thread.Sleep(20);
                }

                var key = Console.ReadKey(intercept: true);
                if (key.Key == ConsoleKey.Enter)
                {
                    Console.WriteLine();
                    return text.ToString().Trim();
                }

                if (key.Key == ConsoleKey.Backspace && text.Length > 0)
                {
                    text.Length--;
                }
                else if (!char.IsControl(key.KeyChar))
                {
                    text.Append(key.KeyChar);
                }
            }
        }
    }

    /// <summary>
    /// macOS. <see cref="Console.ReadKey(bool)"/> hides only what arrives while it waits: a terminal shows the rest of a paste.
    /// So the echo is off for the whole line here.
    /// </summary>
    private string ReadHiddenLine(string question)
    {
        var settings = new byte[SettingsSize];
        if (tcgetattr(StandardInput, settings) != 0)
        {
            throw new IOException("no terminal");
        }

        var hidden = (byte[])settings.Clone();
        hidden[LocalFlagsOffset] &= unchecked((byte)~EchoFlag);
        var buffer = new byte[1024];
        try
        {
            if (tcsetattr(StandardInput, FlushInput, hidden) != 0)
            {
                throw new IOException("the terminal does not hide what is typed");
            }

            Console.Write(question + " ");
            var input = new PollEntry { Descriptor = StandardInput, Events = Readable };
            while (poll(ref input, 1, 50) <= 0)
            {
                cancellationToken.ThrowIfCancellationRequested(); // Ctrl+C does not end a blocking read.
            }

            var length = read(StandardInput, buffer, (nuint)buffer.Length);
            return length > 0 ? Encoding.UTF8.GetString(buffer, 0, (int)length).Trim() : throw new IOException("the terminal closed");
        }
        finally
        {
            _ = tcsetattr(StandardInput, FlushInput, settings);
            CryptographicOperations.ZeroMemory(buffer);
            Console.WriteLine();
        }
    }

    [DllImport("libSystem.dylib")]
    private static extern int tcgetattr(int descriptor, byte[] settings);

    [DllImport("libSystem.dylib")]
    private static extern int tcsetattr(int descriptor, int when, byte[] settings);

    [DllImport("libSystem.dylib")]
    private static extern int poll(ref PollEntry entries, uint count, int milliseconds);

    [DllImport("libSystem.dylib")]
    private static extern nint read(int descriptor, byte[] buffer, nuint size);

    [StructLayout(LayoutKind.Sequential)]
    private struct PollEntry
    {
        internal int Descriptor;
        internal short Events;
        internal short Returned;
    }
}
