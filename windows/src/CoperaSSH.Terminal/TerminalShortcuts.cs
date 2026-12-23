namespace CoperaSSH.Terminal;

/// <summary>
/// Keys the page hands to the app instead of the shell, written <c>ctrl+alt+shift+key</c> in that order and in lower case.
/// Ctrl with a letter alone belongs to the shell. Copy and paste need no entry: the page handles them.
/// </summary>
public static class TerminalShortcuts
{
    public const string NewTab = "ctrl+shift+t";
    public const string CloseTab = "ctrl+shift+w";
    public const string NextTab = "ctrl+tab";
    public const string PreviousTab = "ctrl+shift+tab";
    public const string Settings = "ctrl+,";
    public const string Clear = "ctrl+shift+k";
    public const string FullScreen = "f11";

    /// <summary><c>ctrl+alt+1</c> to <c>ctrl+alt+9</c>; the numbers of <c>SessionTabs.Select</c>.</summary>
    public const string TabNumberPrefix = "ctrl+alt+";

    public static IReadOnlyList<string> Defaults { get; } =
    [
        NewTab, CloseTab, NextTab, PreviousTab, Settings, Clear, FullScreen,
        .. Enumerable.Range(1, 9).Select(number => $"{TabNumberPrefix}{number}"),
    ];
}
