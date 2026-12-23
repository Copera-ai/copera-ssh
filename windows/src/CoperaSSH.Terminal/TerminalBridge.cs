using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization.Metadata;
using CoperaSSH.Ssh;

namespace CoperaSSH.Terminal;

/// <summary>Where the user asked for the context menu, in device-independent pixels from the page's corner.</summary>
public sealed record TerminalMenuRequest(double X, double Y, bool HasSelection);

/// <summary>
/// The host side of the terminal page. It moves output to the page no faster than the page draws it, sends input back,
/// and turns the page's requests into events. Create and use it on the UI thread.
/// </summary>
public sealed class TerminalBridge : IDisposable
{
    /// <summary>Output the page has not drawn yet. Beyond it the bridge stops reading, which in the end slows the server.</summary>
    internal const int MaxUndrawn = 512 * 1024;

    private readonly ITerminalPage _page;
    private readonly IReadOnlyList<string> _shortcuts;
    private TerminalAppearance _appearance;
    private CancellationTokenSource? _attached;
    private ITerminalChannel? _channel;
    private TaskCompletionSource _drawn = new();
    private int _undrawn;
    private bool _hadChannel;

    public TerminalBridge(ITerminalPage page, TerminalAppearance appearance, IReadOnlyList<string>? shortcuts = null) =>
        (_page, _appearance, _shortcuts) = (page, appearance, shortcuts ?? TerminalShortcuts.Defaults);

    /// <summary>The page can show output. Raised again when the page was loaded anew.</summary>
    public event Action? Ready;

    /// <summary>Set by the program in the terminal. Untrusted text, without control characters and at most 256 long.</summary>
    public event Action<string>? TitleChanged;

    /// <summary>Only with <see cref="TerminalBell.Sound"/>.</summary>
    public event Action? Bell;

    /// <summary>Put this text on the clipboard: the user copied, or a program asked (OSC 52).</summary>
    public event Action<string>? CopyRequested;

    /// <summary>The user pressed a paste key: read the clipboard and call <see cref="Paste"/>.</summary>
    public event Action? PasteRequested;

    /// <summary>One of the shortcuts given to the constructor.</summary>
    public event Action<string>? ShortcutPressed;

    /// <summary>Ctrl+click on a web link. Always http or https; open it in the default browser.</summary>
    public event Action<Uri>? LinkActivated;

    public event Action<TerminalMenuRequest>? MenuRequested;

    /// <summary>The attached session ended and all of its output was sent to the page.</summary>
    public event Action? OutputFinished;

    /// <summary>Something for the diagnostic log.</summary>
    public event Action<string>? Logged;

    public bool IsReady { get; private set; }

    /// <summary>The size to connect with. Kept up to date by the page.</summary>
    public TerminalSize Size { get; private set; } = new();

    /// <summary>Shows a session. The one before is let go; its text, also what is on the screen, moves to the scrollback.</summary>
    public void Attach(ITerminalChannel channel)
    {
        ArgumentNullException.ThrowIfNull(channel);
        Detach();
        _channel = channel;
        _attached = new CancellationTokenSource();
        channel.Resize(Size.Columns, Size.Rows);
        _ = PumpAsync(channel, _hadChannel, _attached.Token);
        _hadChannel = true;
    }

    /// <summary>Stops output and input. The session itself goes on.</summary>
    public void Detach()
    {
        _attached?.Cancel();
        _attached?.Dispose();
        _attached = null;
        _channel = null;
    }

    public void Apply(TerminalAppearance appearance)
    {
        ArgumentNullException.ThrowIfNull(appearance);
        _appearance = appearance;
        if (IsReady)
        {
            PostOptions();
        }
    }

    /// <summary>Types text as it is.</summary>
    public void Send(string text) => _channel?.Write(Encoding.UTF8.GetBytes(text));

    /// <summary>
    /// Pastes text; several lines arrive as one block in programs that support it (bracketed paste). Control characters
    /// are dropped: hidden in copied text, they could end that block early and run a command.
    /// </summary>
    public void Paste(string text)
    {
        ArgumentNullException.ThrowIfNull(text);
        var clean = string.Concat(text.Where(character => !char.IsControl(character) || character is '\t' or '\r' or '\n'));
        if (clean.Length > 0)
        {
            Command("paste", clean);
        }
    }

    /// <summary>Give the browser control the focus first.</summary>
    public void Focus() => Command("focus");

    /// <summary>Answers with <see cref="CopyRequested"/> when something is selected.</summary>
    public void CopySelection() => Command("copy");

    public void SelectAll() => Command("selectAll");

    /// <summary>Clears the scrollback and the screen, except for the line of the cursor.</summary>
    public void Clear() => Command("clear");

    /// <summary>
    /// Handles one message of the page. The app passes <c>WebMessageAsJson</c>, after checking that
    /// <see cref="TerminalPage.IsPage"/> holds for the message's source.
    /// </summary>
    public void Receive(string json)
    {
        PageMessage? message;
        try
        {
            message = JsonSerializer.Deserialize(json, MessageJson.Default.PageMessage);
        }
        catch (JsonException)
        {
            message = null;
        }

        if (message is null)
        {
            Logged?.Invoke("The terminal page sent a message that is not valid");
            return;
        }

        Handle(message);
    }

    public void Dispose() => Detach();

    private void Handle(PageMessage message)
    {
        var data = message.Data ?? "";
        switch (message.Type)
        {
            case "hello":
                // Also after the page crashed and was loaded again: nothing it had not drawn will be answered.
                IsReady = false;
                PostOptions();
                break;
            case "ready":
                IsReady = true;
                Drawn(_undrawn);
                SetSize(message);
                Ready?.Invoke();
                break;
            case "size":
                SetSize(message);
                break;
            case "ack":
                Drawn(message.Count);
                break;
            case "in":
                Send(data);
                break;
            case "bin":
                SendBinary(data);
                break;
            case "copy" when data.Length > 0:
                CopyRequested?.Invoke(data);
                break;
            case "paste":
                PasteRequested?.Invoke();
                break;
            case "key" when _shortcuts.Contains(data):
                ShortcutPressed?.Invoke(data);
                break;
            case "title":
                TitleChanged?.Invoke(CleanTitle(data));
                break;
            case "bell" when _appearance.Bell == TerminalBell.Sound:
                Bell?.Invoke();
                break;
            case "link" when Uri.TryCreate(data, UriKind.Absolute, out var uri)
                && (uri.Scheme == Uri.UriSchemeHttps || uri.Scheme == Uri.UriSchemeHttp):
                LinkActivated?.Invoke(uri);
                break;
            case "menu":
                MenuRequested?.Invoke(new TerminalMenuRequest(message.X, message.Y, message.Selection));
                break;
            case "log":
                Logged?.Invoke(data);
                break;
        }
    }

    private async Task PumpAsync(ITerminalChannel channel, bool follows, CancellationToken cancellationToken)
    {
        try
        {
            await foreach (var output in channel.ReadOutputAsync(cancellationToken))
            {
                // The page moves the old text away, for which it must have drawn all of it.
                while (!IsReady || _undrawn >= (follows ? 1 : MaxUndrawn))
                {
                    await _drawn.Task.WaitAsync(cancellationToken);
                }

                if (follows)
                {
                    Command("next");
                    follows = false;
                }

                _undrawn += output.Length;
                Post(new HostCommand("out", Convert.ToBase64String(output.Span), output.Length), MessageJson.Default.HostCommand);
            }

            if (!cancellationToken.IsCancellationRequested)
            {
                OutputFinished?.Invoke();
            }
        }
        catch (OperationCanceledException)
        {
            // Another session was attached, or the tab closed.
        }
    }

    private void Drawn(int count)
    {
        _undrawn = Math.Max(0, _undrawn - Math.Max(0, count));
        var waiting = _drawn;
        _drawn = new TaskCompletionSource();
        waiting.SetResult();
    }

    private void SetSize(PageMessage message)
    {
        if (message is { Columns: > 0, Rows: > 0 })
        {
            Size = new TerminalSize(message.Columns, message.Rows);
            _channel?.Resize(Size.Columns, Size.Rows);
        }
    }

    /// <summary>Old mouse reports, which are bytes and not text.</summary>
    private void SendBinary(string base64)
    {
        var bytes = new byte[base64.Length];
        if (Convert.TryFromBase64String(base64, bytes, out var length))
        {
            _channel?.Write(bytes.AsSpan(0, length));
        }
    }

    private void PostOptions() => Post(HostOptions.From(_appearance, _shortcuts), MessageJson.Default.HostOptions);

    private void Command(string type, string? data = null)
    {
        if (IsReady)
        {
            Post(new HostCommand(type, data), MessageJson.Default.HostCommand);
        }
    }

    private void Post<T>(T message, JsonTypeInfo<T> type) => _page.Post(JsonSerializer.Serialize(message, type));

    private static string CleanTitle(string title)
    {
        const int maxLength = 256;
        var clean = string.Concat(title.Where(character => !char.IsControl(character)));
        return clean.Length <= maxLength ? clean : clean[..maxLength];
    }
}
