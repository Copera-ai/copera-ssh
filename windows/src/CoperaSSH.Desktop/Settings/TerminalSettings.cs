using CoperaSSH.Core;
using CoperaSSH.Ssh;
using CoperaSSH.Terminal;

namespace CoperaSSH.Desktop;

/// <summary>Settings of the terminals on this computer. They are not synced.</summary>
public sealed record TerminalSettings
{
    public string FontName { get; init; } = TerminalAppearance.DefaultFontName;

    public double FontSize { get; init; } = 13;

    /// <summary>For hosts that did not choose a theme.</summary>
    public string ThemeId { get; init; } = TerminalTheme.DefaultId;

    public int ScrollbackLines { get; init; } = 40_000;

    public TerminalCursorStyle CursorStyle { get; init; } = TerminalCursorStyle.Block;

    public bool CursorBlinks { get; init; } = true;

    public TerminalBell Bell { get; init; } = TerminalBell.Visual;

    /// <summary>Zero turns the question to the server off.</summary>
    public int KeepaliveSeconds { get; init; } = 30;

    public Keepalive ToKeepalive() => KeepaliveSeconds > 0 ? new Keepalive(TimeSpan.FromSeconds(KeepaliveSeconds)) : Keepalive.Off;

    /// <param name="themeId">The host's own theme, when it has one.</param>
    public TerminalAppearance ToAppearance(string? themeId) => new()
    {
        Theme = TerminalTheme.Named(themeId ?? ThemeId),
        FontName = FontName.NonBlank() ?? TerminalAppearance.DefaultFontName,
        FontSize = FontSize,
        ScrollbackLines = ScrollbackLines,
        CursorStyle = CursorStyle,
        CursorBlinks = CursorBlinks,
        Bell = Bell,
    };
}
