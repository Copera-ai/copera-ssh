using CoperaSSH.Core;

namespace CoperaSSH.Terminal;

public enum TerminalCursorStyle
{
    Block,
    Underline,
    Bar,
}

public enum TerminalBell
{
    None,

    /// <summary>The app plays a sound on <see cref="TerminalBridge.Bell"/>.</summary>
    Sound,

    /// <summary>The terminal flashes.</summary>
    Visual,
}

/// <summary>How a terminal looks. Can change while a session runs.</summary>
public sealed record TerminalAppearance
{
    public const string DefaultFontName = "Cascadia Mono";
    public const double MinFontSize = 6;
    public const double MaxFontSize = 72;
    public const int MaxScrollbackLines = 200_000;

    public TerminalTheme Theme { get; init; } = TerminalTheme.Dracula;

    public string FontName { get; init; } = DefaultFontName;

    public double FontSize
    {
        get;
        init => field = Math.Clamp(value, MinFontSize, MaxFontSize);
    } = 13;

    public TerminalCursorStyle CursorStyle { get; init; } = TerminalCursorStyle.Block;

    public bool CursorBlinks { get; init; } = true;

    public int ScrollbackLines
    {
        get;
        init => field = Math.Clamp(value, 0, MaxScrollbackLines);
    } = 10_000;

    public TerminalBell Bell { get; init; } = TerminalBell.Visual;
}
