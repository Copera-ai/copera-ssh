using CoperaSSH.Core;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;

namespace CoperaSSH.App.Controls;

/// <summary>Functions for <c>x:Bind</c>.</summary>
public static class Show
{
    public static Visibility If(bool condition) => condition ? Visibility.Visible : Visibility.Collapsed;

    public static Visibility IfNot(bool condition) => If(!condition);

    public static Visibility IfText(string? text) => If(!string.IsNullOrEmpty(text));

    public static Visibility IfSaving(SaveStatus status) => If(status == SaveStatus.Saving);

    public static Visibility IfSaved(SaveStatus status) => If(status == SaveStatus.Saved);

    /// <summary>Segoe Fluent Icons.</summary>
    public static string Glyph(CardKind kind) => kind switch
    {
        CardKind.Group => Glyphs.Group,
        CardKind.Host => Glyphs.Host,
        CardKind.Key => Glyphs.Key,
        CardKind.KnownHost => Glyphs.Fingerprint,
        _ => "",
    };
}

/// <summary>The Segoe Fluent Icons (and Segoe MDL2 Assets) glyphs used from code.</summary>
public static class Glyphs
{
    public const string Vault = "\uEA18";
    public const string Group = "\uF168";
    public const string Host = "\uE977";
    public const string Key = "\uE8D7";
    public const string Fingerprint = "\uE928";
    public const string Folder = "\uE8B7";
    public const string Add = "\uE710";
    public const string Edit = "\uE70F";
    public const string Delete = "\uE74D";
    public const string Copy = "\uE8C8";
    public const string Move = "\uE8DE";
    public const string Rename = "\uE8AC";
    public const string Connect = "\uE945";
    public const string Close = "\uE711";
    public const string Check = "\uE73E";
    public const string Terminal = "\uE756";
    public const string Sync = "\uE895";
    public const string Warning = "\uE7BA";
    public const string Paste = "\uE77F";
    public const string Person = "\uE77B";
    public const string Plug = "\uE703";
    public const string Search = "\uE721";
    public const string Grid = "\uF0E2";
    public const string List = "\uE8FD";
    public const string ThisPc = "\uE7F8";
    public const string Document = "\uE8A5";
    public const string Picture = "\uEB9F";
    public const string Archive = "\uF012";
    public const string Code = "\uE943";
    public const string Link = "\uE71B";
    public const string Unknown = "\uE9CE";
    public const string Open = "\uE8E5";
    public const string CopyAcross = "\uE8AB";
    public const string Refresh = "\uE72C";
    public const string NewFolder = "\uE8F4";
    public const string ShowHidden = "\uE890";
    public const string HideHidden = "\uED1A";
    public const string Lock = "\uE72E";
    public const string SelectAll = "\uE8B3";
    public const string Upload = "\uE898";
    public const string Download = "\uE896";
    public const string More = "\uE712";
    public const string Globe = "\uE774";
    public const string Approve = "\uE8FB";
    public const string Shield = "\uEA18";
    public const string Devices = "\uE772";
    public const string People = "\uE716";
    public const string Save = "\uE74E";
    public const string Offline = "\uF384";
    public const string Cloud = "\uE753";
    public const string ChevronUp = "\uE70E";
    public const string ChevronDown = "\uE70D";
}
