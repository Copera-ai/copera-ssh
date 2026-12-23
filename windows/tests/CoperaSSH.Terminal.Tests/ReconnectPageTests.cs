using System.Diagnostics;
using System.Net;
using System.Text.RegularExpressions;

namespace CoperaSSH.Terminal.Tests;

/// <summary>
/// The real page in a browser without a window. Needs <c>COPERA_SSH_BROWSER</c>: the path of Chrome or Edge. Skipped otherwise.
/// </summary>
[AttributeUsage(AttributeTargets.Method)]
internal sealed class BrowserTheoryAttribute : TheoryAttribute
{
    public BrowserTheoryAttribute() => Skip = ReconnectPageTests.Browser is null ? "COPERA_SSH_BROWSER is not set" : null;
}

public sealed partial class ReconnectPageTests : IDisposable
{
    /// <summary>Stands in for WebView2, and keeps the terminal the page makes within reach.</summary>
    private const string Before = """
        const listeners = [];
        const acks = [];
        window.chrome = window.chrome || {};
        window.chrome.webview = {
          postMessage: message => message.t === "ack" ? acks.shift()() : message.t === "hello" ? setTimeout(run, 0) : null,
          addEventListener: (_, listener) => listeners.push(listener),
        };
        const send = message => listeners.forEach(listener => listener({ data: message }));
        const out = text => new Promise(resolve => { acks.push(resolve); send({ t: "out", d: btoa(text), n: text.length }); });
        const Original = window.Terminal;
        window.Terminal = class extends Original { constructor(options) { super(options); window.term = this; } };
        """;

    private const string Run = """
        async function run() {
          send({ t: "options", shortcuts: [], flashOnBell: false, cursorBlink: false, cursorStyle: "block", fontName: "monospace",
            fontSize: 13, scrollback: 1000, theme: { background: "#000000" } });
          await out(FIRST);
          NEXT
          await out(SECOND);
          const buffer = term.buffer.normal;
          const lines = [];
          for (let row = 0; row < buffer.length; row++) lines.push(buffer.getLine(row).translateToString(true));
          const result = document.createElement("pre");
          result.id = "result";
          result.textContent = lines.join("\n");
          document.body.append(result);
        }
        """;

    private readonly string _folder = Path.Join(Path.GetTempPath(), $"copera-page-{Guid.NewGuid():N}");

    internal static string? Browser { get; } = Environment.GetEnvironmentVariable("COPERA_SSH_BROWSER") is { Length: > 0 } path ? path : null;

    public void Dispose() => Directory.Delete(_folder, recursive: true);

    /// <summary>A Windows server begins by clearing the screen; a Unix shell writes from where the cursor is.</summary>
    [BrowserTheory]
    [InlineData("old 1\\r\\nold 2\\r\\n$ ", "\\x1b[2J\\x1b[m\\x1b[Hnew")]
    [InlineData("old 1\\r\\nold 2\\r\\n$ ", "new")]
    [InlineData("old 1\\r\\nold 2\\r\\n\\x1b[?1049heditor", "\\x1b[2J\\x1b[m\\x1b[Hnew")]
    [InlineData("old 1\\r\\nold 2\\r\\n\\x1b[?1049heditor", "new")]
    [InlineData("old 1\\r\\nold 2\\r\\n\\x1b[H\\x1b[3", "new")]
    public async Task The_text_of_the_last_session_stays_after_a_reconnect(string first, string second)
    {
        var lines = await ShowAsync(first, second, next: true);

        Assert.Equal(1, lines.Count(line => line == "old 1"));
        Assert.Equal(1, lines.Count(line => line == "old 2"));
        Assert.Equal("new", lines.Last(line => line.Length > 0));
        Assert.DoesNotContain(lines, line => line.Contains("editor", StringComparison.Ordinal));
    }

    /// <summary>Otherwise the test above would prove nothing.</summary>
    [BrowserTheory]
    [InlineData("old 1\\r\\nold 2\\r\\n$ ", "\\x1b[2J\\x1b[m\\x1b[Hnew")]
    public async Task Without_the_command_the_text_is_lost(string first, string second)
    {
        var lines = await ShowAsync(first, second, next: false);

        Assert.Contains("new", lines);
        Assert.DoesNotContain("old 1", lines);
    }

    private async Task<string[]> ShowAsync(string first, string second, bool next)
    {
        Directory.CreateDirectory(_folder);
        foreach (var file in Directory.EnumerateFiles(TerminalPage.Folder))
        {
            File.Copy(file, Path.Join(_folder, Path.GetFileName(file)), overwrite: true);
        }

        var index = Path.Join(_folder, "index.html");
        var html = Policy().Replace(await File.ReadAllTextAsync(index), "") // 'self' means nothing for a file
            .Replace("<script src=\"page.js\">", "<script src=\"test.js\"></script><script src=\"page.js\">", StringComparison.Ordinal);
        await File.WriteAllTextAsync(index, html);
        await File.WriteAllTextAsync(Path.Join(_folder, "test.js"), Before + "\n" + Run
            .Replace("FIRST", $"\"{first}\"", StringComparison.Ordinal)
            .Replace("SECOND", $"\"{second}\"", StringComparison.Ordinal)
            .Replace("NEXT", next ? "send({ t: \"next\" });" : "", StringComparison.Ordinal));

        var start = new ProcessStartInfo(Browser!) { RedirectStandardOutput = true, RedirectStandardError = true };
        foreach (var argument in new[]
        {
            "--headless=new", "--disable-gpu", "--no-first-run", $"--user-data-dir={Path.Join(_folder, "profile")}",
            "--virtual-time-budget=10000", "--dump-dom", new Uri(index).AbsoluteUri,
        })
        {
            start.ArgumentList.Add(argument);
        }

        using var process = Process.Start(start)!;
        var errors = process.StandardError.ReadToEndAsync();
        var page = await process.StandardOutput.ReadToEndAsync().WaitAsync(TimeSpan.FromSeconds(60));
        await process.WaitForExitAsync();
        var result = Result().Match(page);
        Assert.True(result.Success, await errors);
        return WebUtility.HtmlDecode(result.Groups[1].Value).ReplaceLineEndings("\n").Split('\n'); // Edge writes CRLF
    }

    [GeneratedRegex("<meta http-equiv=\"Content-Security-Policy\"[^>]*>")]
    private static partial Regex Policy();

    [GeneratedRegex("<pre id=\"result\">(.*?)</pre>", RegexOptions.Singleline)]
    private static partial Regex Result();
}
