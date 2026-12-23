using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using System.Threading.Channels;
using CoperaSSH.Core;
using CoperaSSH.Ssh;

namespace CoperaSSH.Terminal.Tests;

public class TerminalBridgeTests
{
    private readonly FakePage _page = new();

    [Fact]
    public void The_page_gets_its_options_before_anything_else() => UiThread.Run(async () =>
    {
        using var bridge = new TerminalBridge(_page, new TerminalAppearance { FontName = "Mono", FontSize = 500, CursorStyle = TerminalCursorStyle.Bar });
        var channel = new FakeChannel("early");
        bridge.Attach(channel);
        bridge.Focus();
        await Task.Delay(30);
        Assert.Empty(_page.Messages);

        bridge.Receive("""{"t":"hello"}""");
        var options = Assert.Single(_page.Messages);
        Assert.Equal(("options", "Mono", 72.0, "bar"), (
            Text(options, "t"), Text(options, "fontName"), options.GetProperty("fontSize").GetDouble(), Text(options, "cursorStyle")));
        var theme = options.GetProperty("theme");
        Assert.Equal(TerminalTheme.Dracula.Background.ToString(), Text(theme, "background"));
        Assert.Equal(TerminalTheme.Dracula.Ansi[9].ToString(), Text(theme, "brightRed"));
        Assert.Equal(21, theme.EnumerateObject().Count());

        bridge.Receive("""{"t":"ready","cols":120,"rows":40}""");
        await UiThread.Until(() => _page.Messages.Count == 2);
        Assert.Equal("early", _page.Output);
        Assert.Equal(new TerminalSize(120, 40), bridge.Size);
        Assert.Equal((120, 40), channel.Sizes[^1]);
    });

    [Fact]
    public void Output_waits_for_the_page_to_draw() => UiThread.Run(async () =>
    {
        using var bridge = ReadyBridge();
        var channel = new FakeChannel();
        bridge.Attach(channel);
        for (var chunk = 0; chunk < 40; chunk++)
        {
            channel.Output(new string('x', 64 * 1024));
        }

        await Task.Delay(100);
        var sent = _page.Output.Length;
        Assert.Equal(TerminalBridge.MaxUndrawn, sent);

        bridge.Receive("""{"t":"ack","n":65536}""");
        await UiThread.Until(() => _page.Output.Length == sent + (64 * 1024));
        await Task.Delay(50);
        Assert.Equal(sent + (64 * 1024), _page.Output.Length);
    });

    [Fact]
    public void A_page_loaded_again_goes_on() => UiThread.Run(async () =>
    {
        using var bridge = ReadyBridge();
        var channel = new FakeChannel();
        bridge.Attach(channel);
        channel.Output(new string('x', TerminalBridge.MaxUndrawn));
        channel.Output("after");
        await UiThread.Until(() => _page.Output.Length == TerminalBridge.MaxUndrawn);

        bridge.Receive("""{"t":"hello"}""");
        await Task.Delay(30);
        Assert.False(bridge.IsReady);
        bridge.Receive("""{"t":"ready","cols":80,"rows":24}""");

        await UiThread.Until(() => _page.Output.EndsWith("after", StringComparison.Ordinal));
    });

    [Fact]
    public void Input_reaches_the_session_as_bytes() => UiThread.Run(() =>
    {
        using var bridge = ReadyBridge();
        bridge.Receive("""{"t":"in","d":"nobody"}""");
        var channel = new FakeChannel();
        bridge.Attach(channel);

        bridge.Receive("""{"t":"in","d":"é\u0003"}""");
        bridge.Receive("""{"t":"bin","d":"/w=="}""");
        bridge.Receive("""{"t":"bin","d":"***"}""");
        bridge.Receive("""{"t":"size","cols":0,"rows":5}""");
        bridge.Receive("""{"t":"size","cols":100,"rows":30}""");

        Assert.Equal([0xC3, 0xA9, 0x03, 0xFF], channel.Input);
        Assert.Equal([(80, 24), (100, 30)], channel.Sizes);
        return Task.CompletedTask;
    });

    [Fact]
    public void A_new_session_replaces_the_old_one_and_resets_its_modes() => UiThread.Run(async () =>
    {
        using var bridge = ReadyBridge();
        var finished = 0;
        bridge.OutputFinished += () => finished++;
        var (first, second) = (new FakeChannel("one"), new FakeChannel("two"));
        bridge.Attach(first);
        await UiThread.Until(() => _page.Output == "one");

        bridge.Attach(second);
        first.Output("late");
        first.Finish();
        await Task.Delay(50);
        Assert.Equal("one", _page.Output); // the page has not drawn it yet
        bridge.Receive("""{"t":"ack","n":3}""");
        await UiThread.Until(() => _page.Output.EndsWith("two", StringComparison.Ordinal));
        Assert.Equal(["options", "out", "next", "out"], _page.Messages.Select(message => Text(message, "t")));
        Assert.DoesNotContain("late", _page.Output, StringComparison.Ordinal);
        Assert.Equal(0, finished);

        bridge.Receive("""{"t":"in","d":"x"}""");
        Assert.Empty(first.Input);
        second.Finish();
        await UiThread.Until(() => finished == 1);
    });

    [Fact]
    public void Requests_of_the_page_become_events() => UiThread.Run(() =>
    {
        using var bridge = ReadyBridge(new TerminalAppearance { Bell = TerminalBell.Sound });
        List<string> seen = [];
        bridge.TitleChanged += title => seen.Add($"title {title}");
        bridge.CopyRequested += text => seen.Add($"copy {text}");
        bridge.PasteRequested += () => seen.Add("paste");
        bridge.ShortcutPressed += name => seen.Add($"key {name}");
        bridge.LinkActivated += link => seen.Add($"link {link}");
        bridge.MenuRequested += menu => seen.Add($"menu {menu.X} {menu.Y} {menu.HasSelection}");
        bridge.Bell += () => seen.Add("bell");
        bridge.Logged += line => seen.Add($"log {line}");

        foreach (var json in new[]
        {
            """{"t":"title","d":"a\u001b\u0007b"}""", """{"t":"copy","d":"text"}""", """{"t":"copy","d":""}""", """{"t":"paste"}""",
            """{"t":"key","d":"ctrl+shift+t"}""", """{"t":"key","d":"ctrl+q"}""", """{"t":"link","d":"https://a.example/x"}""",
            """{"t":"link","d":"file:///etc/passwd"}""", """{"t":"link","d":"javascript:alert(1)"}""",
            """{"t":"menu","x":1.5,"y":2,"selection":true}""", """{"t":"bell"}""", """{"t":"unknown"}""", "not json", "null", "[]",
        })
        {
            bridge.Receive(json);
        }

        Assert.Equal(
            [
                "title ab", "copy text", "paste", "key ctrl+shift+t", "link https://a.example/x", FormattableString.Invariant($"menu {1.5} 2 True"),
                "bell", .. Enumerable.Repeat("log The terminal page sent a message that is not valid", 3),
            ],
            seen);
        return Task.CompletedTask;
    });

    [Theory]
    [InlineData("one\r\ntwo\tx", "one\r\ntwo\tx")]
    [InlineData("safe\u001b[201~\rrm x\r", "safe[201~\rrm x\r")]
    [InlineData("a\u009b201~b\u0000\u0003", "a201~b")]
    public void Pasted_text_cannot_end_the_paste_early(string text, string expected) => UiThread.Run(() =>
    {
        using var bridge = ReadyBridge();
        bridge.Paste(text);
        bridge.Paste("\u001b");

        Assert.Equal(expected, Text(_page.Messages[^1], "d"));
        Assert.Equal(2, _page.Messages.Count);
        return Task.CompletedTask;
    });

    [Fact]
    public void A_changed_appearance_is_applied_at_once() => UiThread.Run(() =>
    {
        using var bridge = ReadyBridge();

        bridge.Apply(new TerminalAppearance { ScrollbackLines = 5, Bell = TerminalBell.None });

        Assert.Equal((5, false), (
            _page.Messages[^1].GetProperty("scrollback").GetInt32(), _page.Messages[^1].GetProperty("flashOnBell").GetBoolean()));
        return Task.CompletedTask;
    });

    private TerminalBridge ReadyBridge(TerminalAppearance? appearance = null)
    {
        var bridge = new TerminalBridge(_page, appearance ?? new TerminalAppearance());
        bridge.Receive("""{"t":"hello"}""");
        bridge.Receive("""{"t":"ready","cols":80,"rows":24}""");
        return bridge;
    }

    private static string? Text(JsonElement message, string name) => message.GetProperty(name).GetString();

    private sealed class FakePage : ITerminalPage
    {
        private readonly StringBuilder _output = new();

        internal List<JsonElement> Messages { get; } = [];

        internal string Output => _output.ToString();

        public void Post(string json)
        {
            var message = JsonDocument.Parse(json).RootElement;
            Messages.Add(message);
            if (Text(message, "t") == "out")
            {
                var bytes = Convert.FromBase64String(Text(message, "d")!);
                Assert.Equal(bytes.Length, message.GetProperty("n").GetInt32());
                _output.Append(Encoding.UTF8.GetString(bytes));
            }
        }
    }

    private sealed class FakeChannel : ITerminalChannel
    {
        private readonly Channel<byte[]> _output = Channel.CreateUnbounded<byte[]>();

        internal FakeChannel(string? output = null)
        {
            if (output is not null)
            {
                Output(output);
            }
        }

        internal List<byte> Input { get; } = [];

        internal List<(int Columns, int Rows)> Sizes { get; } = [];

        public async IAsyncEnumerable<ReadOnlyMemory<byte>> ReadOutputAsync([EnumeratorCancellation] CancellationToken cancellationToken = default)
        {
            await foreach (var chunk in _output.Reader.ReadAllAsync(cancellationToken))
            {
                yield return chunk;
            }
        }

        public void Write(ReadOnlySpan<byte> data) => Input.AddRange(data);

        public void Resize(int columns, int rows) => Sizes.Add((columns, rows));

        internal void Output(string text) => _output.Writer.TryWrite(Encoding.UTF8.GetBytes(text));

        internal void Finish() => _output.Writer.Complete();
    }
}
