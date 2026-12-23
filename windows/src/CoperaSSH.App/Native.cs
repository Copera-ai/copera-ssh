using System.Runtime.InteropServices;

namespace CoperaSSH.App;

/// <summary>The few Win32 calls the window needs.</summary>
internal static partial class Native
{
    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool AllowSetForegroundWindow(uint processId);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetForegroundWindow(nint window);

    [LibraryImport("user32.dll")]
    private static partial nint GetForegroundWindow();

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static unsafe partial bool FlashWindowEx(FlashInfo* flash);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static partial bool MessageBeep(uint type);

    [LibraryImport("user32.dll")]
    public static partial uint GetDpiForWindow(nint window);

    [LibraryImport("user32.dll")]
    private static partial nint GetDC(nint window);

    [LibraryImport("user32.dll")]
    private static partial int ReleaseDC(nint window, nint context);

    [LibraryImport("gdi32.dll")]
    private static unsafe partial int EnumFontFamiliesExW(
        nint context, LogFont* filter, delegate* unmanaged<LogFont*, nint, uint, nint, int> found, nint parameter, uint flags);

    /// <summary>Asks for the focus once. If Windows refuses, the taskbar button flashes until the window is activated.</summary>
    public static unsafe void AskForFocus(nint window)
    {
        const uint Tray = 2;
        const uint UntilActivated = 12;
        if (!SetForegroundWindow(window) || GetForegroundWindow() != window)
        {
            var flash = new FlashInfo { Size = (uint)sizeof(FlashInfo), Window = window, Flags = Tray | UntilActivated, Count = uint.MaxValue };
            _ = FlashWindowEx(&flash);
        }
    }

    /// <summary>The installed fonts whose characters all have the same width, by name.</summary>
    public static unsafe IReadOnlyList<string> FixedWidthFonts()
    {
        var names = new SortedSet<string>(StringComparer.CurrentCultureIgnoreCase);
        var handle = GCHandle.Alloc(names);
        var context = GetDC(0);
        try
        {
            var filter = new LogFont { CharSet = 1 }; // DEFAULT_CHARSET: every font, once for each script.
            _ = EnumFontFamiliesExW(context, &filter, &OnFont, GCHandle.ToIntPtr(handle), 0);
        }
        finally
        {
            _ = ReleaseDC(0, context);
            handle.Free();
        }

        return [.. names];
    }

    [UnmanagedCallersOnly]
    private static unsafe int OnFont(LogFont* font, nint metrics, uint type, nint parameter)
    {
        const int PitchMask = 3;
        const int FixedPitch = 1;
        const uint TrueType = 4;
        var name = new string(font->FaceName);
        if ((font->PitchAndFamily & PitchMask) == FixedPitch && (type & TrueType) != 0 && !name.StartsWith('@'))
        {
            ((SortedSet<string>)GCHandle.FromIntPtr(parameter).Target!).Add(name);
        }

        return 1;
    }

    /// <summary>FLASHWINFO.</summary>
    [StructLayout(LayoutKind.Sequential)]
    private struct FlashInfo
    {
        public uint Size;
        public nint Window;
        public uint Flags, Count, Timeout;
    }

    /// <summary>LOGFONTW.</summary>
    [StructLayout(LayoutKind.Sequential)]
    private unsafe struct LogFont
    {
        public int Height, Width, Escapement, Orientation, Weight;
        public byte Italic, Underline, StrikeOut, CharSet, OutPrecision, ClipPrecision, Quality, PitchAndFamily;
        public fixed char FaceName[32];
    }
}
