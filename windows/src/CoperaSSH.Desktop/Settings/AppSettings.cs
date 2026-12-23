using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using CoperaSSH.Core;

namespace CoperaSSH.Desktop;

public enum AppTheme
{
    /// <summary>Follows Windows.</summary>
    System,
    Light,
    Dark,
}

public enum CardLayout
{
    Grid,
    List,
}

/// <summary>Place of the main window, in screen pixels.</summary>
public sealed record WindowPlacement(int X, int Y, int Width, int Height, bool IsMaximized);

/// <summary>What the user chose, kept in a plain file: nothing secret goes in here.</summary>
public sealed record AppSettings
{
    public AppTheme Theme { get; init; }

    public CardLayout Layout { get; init; }

    public ItemSort Sort { get; init; } = ItemSort.Newest;

    public TerminalSettings Terminal { get; init; } = new();

    public WindowPlacement? Window { get; init; }

    public AccountMode Account { get; init; }

    public bool ChecksForUpdates { get; init; } = true;

    /// <summary>The user signs in with something on this PC only: it moves into the account, also after a restart.</summary>
    public bool MovesLocalItems { get; init; }
}

[JsonSourceGenerationOptions(
    WriteIndented = true, UseStringEnumConverter = true, PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase,
    DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull)]
[JsonSerializable(typeof(AppSettings))]
internal sealed partial class SettingsJson : JsonSerializerContext;

/// <summary>Reads the settings once and writes them on every change. Used from the UI thread only.</summary>
public sealed class SettingsStore : ObservableObject
{
    private readonly string? _path;
    private AppSettings _current;

    /// <param name="path"><c>null</c> keeps the settings in memory.</param>
    public SettingsStore(string? path)
    {
        _path = path;
        _current = Load(path);
    }

    public AppSettings Current
    {
        get => _current;
        private set => SetProperty(ref _current, value);
    }

    /// <summary>Applies a change at once. False when it could not be written: it then lasts until the app closes.</summary>
    public bool Update(Func<AppSettings, AppSettings> change)
    {
        ArgumentNullException.ThrowIfNull(change);
        var updated = change(Current);
        if (updated == Current)
        {
            return true;
        }

        Current = updated;
        return _path is null || Save(_path, updated);
    }

    private static AppSettings Load(string? path)
    {
        try
        {
            if (path is null || !File.Exists(path) || JsonNode.Parse(File.ReadAllBytes(path)) is not JsonObject stored)
            {
                return new AppSettings();
            }

            // Generated JSON code gives a setting missing from the file null or zero, not its default. Files of older versions
            // miss the newer settings, so what is stored goes over the defaults.
            var merged = JsonSerializer.SerializeToNode(new AppSettings(), SettingsJson.Default.AppSettings)!.AsObject();
            Merge(stored, merged);
            return merged.Deserialize(SettingsJson.Default.AppSettings)!;
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or JsonException)
        {
            return new AppSettings(); // Preferences only: the defaults are a fair answer to a broken file.
        }
    }

    private static void Merge(JsonObject from, JsonObject into)
    {
        foreach (var (name, value) in from)
        {
            if (value is JsonObject inner && into[name] is JsonObject target)
            {
                Merge(inner, target);
            }
            else if (value is not null)
            {
                into[name] = value.DeepClone();
            }
        }
    }

    private static bool Save(string path, AppSettings settings)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            var draft = path + ".new";
            File.WriteAllBytes(draft, JsonSerializer.SerializeToUtf8Bytes(settings, SettingsJson.Default.AppSettings));
            File.Move(draft, path, overwrite: true);
            return true;
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }
}
