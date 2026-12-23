using CoperaSSH.App.Controls;
using CoperaSSH.Desktop;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;
using Windows.System;

namespace CoperaSSH.App;

// Place, size, theme, shortcuts and closing.
public sealed partial class MainWindow
{
    private const int DefaultWidth = 1280;
    private const int DefaultHeight = 800;
    private const int MinWidth = 960;
    private const int MinHeight = 560;

    private RectInt32 _bounds;
    private bool _mayClose;
    private bool _isClosing;

    private nint Handle => WinRT.Interop.WindowNative.GetWindowHandle(this);

    private double ScreenScale => Native.GetDpiForWindow(Handle) / 96.0;

    internal void BringToFront()
    {
        if (AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } presenter)
        {
            presenter.Restore();
        }

        if (AppWindow.Presenter is OverlappedPresenter { IsAlwaysOnTop: false } window)
        {
            // Windows may refuse the focus, and then the window would stay below. This only raises it, which is always allowed.
            window.IsAlwaysOnTop = true;
            window.IsAlwaysOnTop = false;
        }

        Activate();
        Native.AskForFocus(Handle);
    }

    private void PrepareWindow()
    {
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(DragRegion);
        AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Tall;
        ShowIcon();
        Place();
        AppWindow.Changed += (_, e) =>
        {
            if ((e.DidSizeChange || e.DidPositionChange) && AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Restored })
            {
                _bounds = CurrentBounds();
            }
        };
        Activated += (_, e) =>
        {
            if (_mayClose)
            {
                return; // Closing raises this once more, and the window's properties throw by then.
            }

            var isActive = e.WindowActivationState != WindowActivationState.Deactivated;
            ShowMica(isActive);

            // Locking the PC, sleep and shutdown take the focus too, and may not come back.
            if (!isActive && !_isClosing)
            {
                Guarded.Run(_model.SaveAsync);
            }
        };
        AppWindow.Closing += (_, e) =>
        {
            if (!_mayClose)
            {
                e.Cancel = true;
                Guarded.Run(CloseAsync);
            }
        };
        Root.Loaded += (_, _) => Root.XamlRoot.Changed += (_, _) => SetMinimumSize(); // Another scale.
    }

    /// <summary>
    /// Mica only while the window is active. The app crashed in dcomp.dll when high contrast was turned on or off while
    /// another window covered it (Windows App SDK 2.7.2). An inactive window has a plain background with Mica too.
    /// </summary>
    private void ShowMica(bool isShown)
    {
        if (isShown != (SystemBackdrop is not null))
        {
            SystemBackdrop = isShown ? new MicaBackdrop { Kind = MicaKind.BaseAlt } : null;
            PlainBackground.Visibility = Show.IfNot(isShown);
        }
    }

    /// <summary>Where it was last time, if that is still on a screen; else in the middle of the main one.</summary>
    private void Place()
    {
        var stored = _model.Services.Settings.Current.Window;
        if (stored is not null)
        {
            AppWindow.Move(new PointInt32(stored.X, stored.Y)); // First: the scale of that screen counts for the rest.
        }

        var area = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
        var (width, height) = _options.WindowSize is { } size
            ? ((int)(size.Width * ScreenScale), (int)(size.Height * ScreenScale))
            : stored is not null ? (stored.Width, stored.Height) : ((int)(DefaultWidth * ScreenScale), (int)(DefaultHeight * ScreenScale));
        (width, height) = (Math.Min(width, area.Width), Math.Min(height, area.Height));
        var x = stored?.X ?? area.X + ((area.Width - width) / 2);
        var y = stored?.Y ?? area.Y + ((area.Height - height) / 2);
        AppWindow.MoveAndResize(new RectInt32(
            Math.Clamp(x, area.X, area.X + area.Width - width), Math.Clamp(y, area.Y, area.Y + area.Height - height), width, height));
        _bounds = CurrentBounds();
        SetMinimumSize();
        if (stored?.IsMaximized == true && _options.WindowSize is null)
        {
            ((OverlappedPresenter)AppWindow.Presenter).Maximize();
        }
    }

    private RectInt32 CurrentBounds() => new(AppWindow.Position.X, AppWindow.Position.Y, AppWindow.Size.Width, AppWindow.Size.Height);

    private void SetMinimumSize()
    {
        var presenter = (OverlappedPresenter)AppWindow.Presenter;
        presenter.PreferredMinimumWidth = (int)(MinWidth * ScreenScale);
        presenter.PreferredMinimumHeight = (int)(MinHeight * ScreenScale);
    }

    private void ApplyTheme()
    {
        var theme = _options.Theme ?? _model.Services.Settings.Current.Theme;
        (Root.RequestedTheme, AppWindow.TitleBar.PreferredTheme) = theme switch
        {
            AppTheme.Light => (ElementTheme.Light, TitleBarTheme.Light),
            AppTheme.Dark => (ElementTheme.Dark, TitleBarTheme.Dark),
            _ => (ElementTheme.Default, TitleBarTheme.UseDefaultAppMode),
        };
    }

    private void AddShortcuts()
    {
        foreach (var shortcut in AppCommands.Shortcuts)
        {
            var parts = shortcut.Split('+');
            var accelerator = new KeyboardAccelerator
            {
                Key = parts[^1] switch
                {
                    "tab" => VirtualKey.Tab,
                    "f11" => VirtualKey.F11,
                    "," => (VirtualKey)0xBC, // VK_OEM_COMMA has no name here.
                    [var key] when char.IsAsciiDigit(key) => VirtualKey.Number0 + (key - '0'),
                    [var key] => VirtualKey.A + (key - 'a'),
                    _ => throw new InvalidOperationException(shortcut),
                },
                Modifiers = (parts.Contains("ctrl") ? VirtualKeyModifiers.Control : 0)
                    | (parts.Contains("shift") ? VirtualKeyModifiers.Shift : 0)
                    | (parts.Contains("alt") ? VirtualKeyModifiers.Menu : 0),
            };
            accelerator.Invoked += (_, e) => e.Handled = AppCommands.Run(_model, shortcut);
            Root.KeyboardAccelerators.Add(accelerator);
        }
    }

    /// <summary>The one way out: what was typed last is saved first.</summary>
    private async Task CloseAsync()
    {
        if (_isClosing)
        {
            return;
        }

        _isClosing = true;
        var isConfirmed = false;
        try
        {
            // "Restart to update" has just asked.
            isConfirmed = _updates?.IsRestarting == true || await _model.ConfirmCloseAsync();
        }
        finally
        {
            _isClosing = isConfirmed; // The window must stay closable, whatever happened to the question.
        }

        if (!isConfirmed)
        {
            return;
        }

        var isMaximized = AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Maximized };
        _model.Services.Settings.Update(settings => settings with
        {
            Window = new WindowPlacement(_bounds.X, _bounds.Y, _bounds.Width, _bounds.Height, isMaximized),
        });
        var isSaved = false;
        try
        {
            isSaved = await _model.SaveLastAsync();
        }
        finally
        {
            await _model.DisposeAsync();
            EndUpdates(isSaved);
            _mayClose = true;
            Close();
        }
    }
}
