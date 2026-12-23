using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Keys;

namespace CoperaSSH.Desktop;

public enum NewKeyMode
{
    Paste,
    Import,
    Generate,
}

/// <summary>A key type the Generate tab offers.</summary>
public sealed record KeyTypeChoice(SshKeyGenerationType Type, string Title, string Hint);

/// <summary>New key: paste, import a file, or generate.</summary>
public sealed class NewKeyModel : PanelModel
{
    private readonly Action<ItemId> _created;
    private readonly ObjectId _vaultId;
    private NewKeyMode _mode;
    private string _label = "";
    private string _pastedKey = "";
    private string? _fileName;
    private string _passphrase = "";
    private bool _savesPassphrase;
    private string _error = "";
    private bool _isWorking;
    private bool _isDisposed;
    private CancellationTokenSource? _saving;
    private KeyTypeChoice _keyType = KeyTypes[0];
    private ParsedPrivateKey? _parsed;

    /// <param name="created">Told the new key's id once it is saved.</param>
    public NewKeyModel(MainModel main, Action<ItemId> created)
        : base(main)
    {
        _created = created;
        _vaultId = main.Store.CurrentVaultId;
    }

    public static IReadOnlyList<KeyTypeChoice> KeyTypes { get; } =
    [
        new(SshKeyGenerationType.Ed25519, "ED25519", "Recommended. Works with OpenSSH 6.5 and newer."),
        new(SshKeyGenerationType.EcdsaP256, "ECDSA, 256 bits", "Works with OpenSSH 5.7 and newer."),
        new(SshKeyGenerationType.EcdsaP384, "ECDSA, 384 bits", "Works with OpenSSH 5.7 and newer."),
        new(SshKeyGenerationType.EcdsaP521, "ECDSA, 521 bits", "Works with OpenSSH 5.7 and newer."),
        new(SshKeyGenerationType.Rsa4096, "RSA, 4096 bits", "For older servers and devices."),
        new(SshKeyGenerationType.Rsa2048, "RSA, 2048 bits", "For older servers and devices."),
    ];

    public override string Title => "New Key";

    public NewKeyMode Mode
    {
        get => _mode;
        set
        {
            if (value != _mode)
            {
                ClearInput();
                _mode = value;
                RaisePropertyChanged("");
            }
        }
    }

    public string Label
    {
        get => _label;
        set => SetProperty(ref _label, value);
    }

    public string PastedKey
    {
        get => _pastedKey;
        set
        {
            if (value == _pastedKey)
            {
                return;
            }

            _pastedKey = value;
            Parse(value.NonBlank() is null ? null : () => ParsedPrivateKey.Parse(value));
            if (Label.Length == 0 && _parsed is { Comment.Length: > 0 } parsed)
            {
                Label = parsed.Comment;
            }

            RaisePropertyChanged();
        }
    }

    /// <summary>Name of the file chosen for Import.</summary>
    public string? FileName
    {
        get => _fileName;
        private set => SetProperty(ref _fileName, value);
    }

    /// <summary>What was recognised: format, type, whether it is encrypted. Empty before that.</summary>
    public string Summary => _parsed is null
        ? ""
        : FormatName(_parsed.Format) + (_parsed.Algorithm is { } algorithm ? " " + TypeName(algorithm) : "") + " key"
            + (_parsed.IsEncrypted ? ", encrypted" : "");

    public string Fingerprint => _parsed?.FingerprintSha256 ?? "";

    /// <summary>The key given is encrypted: it opens only with its passphrase.</summary>
    public bool NeedsPassphrase => Mode != NewKeyMode.Generate && _parsed?.IsEncrypted == true;

    public bool ShowsPassphrase => NeedsPassphrase || Mode == NewKeyMode.Generate;

    public string Passphrase
    {
        get => _passphrase;
        set
        {
            SetProperty(ref _passphrase, value);
            RaisePropertyChanged(nameof(CanSavePassphrase));
            RaisePropertyChanged(nameof(CanSave));
        }
    }

    public bool CanSavePassphrase => Passphrase.Length > 0;

    public bool SavesPassphrase
    {
        get => _savesPassphrase;
        set => SetProperty(ref _savesPassphrase, value);
    }

    public KeyTypeChoice KeyType
    {
        get => _keyType;
        set => SetProperty(ref _keyType, value ?? KeyTypes[0]);
    }

    public string Error
    {
        get => _error;
        private set => SetProperty(ref _error, value);
    }

    public bool IsWorking
    {
        get => _isWorking;
        private set
        {
            SetProperty(ref _isWorking, value);
            RaisePropertyChanged(nameof(CanSave));
            RaisePropertyChanged(nameof(SaveTitle));
        }
    }

    public bool CanSave => !IsWorking && (Mode == NewKeyMode.Generate || (_parsed is not null && (!NeedsPassphrase || Passphrase.Length > 0)));

    public string SaveTitle => (Mode == NewKeyMode.Generate, IsWorking) switch
    {
        (true, true) => "Generating…",
        (true, false) => "Generate and save",
        (false, true) => "Saving…",
        (false, false) => "Save key",
    };

    public async Task ChooseFileAsync()
    {
        if (await Main.Services.Shell.PickFileAsync("Import") is { } path)
        {
            await LoadFileAsync(path);
        }
    }

    /// <summary>Reads a key file the user picked or dropped.</summary>
    public async Task LoadFileAsync(string path)
    {
        Mode = NewKeyMode.Import;
        ClearInput();
        FileName = Path.GetFileName(path);
        if (Label.Length == 0)
        {
            Label = KeyImport.LabelFor(path);
        }

        try
        {
            if (new FileInfo(path).Length > KeyImport.MaxFileSize)
            {
                Error = "The file is too large to be a key.";
                return;
            }

            var content = await File.ReadAllBytesAsync(path);
            Parse(() => ParsedPrivateKey.Parse(content));
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            Error = "The file could not be read.";
        }
    }

    public async Task SaveAsync()
    {
        if (!CanSave)
        {
            return;
        }

        IsWorking = true;
        Error = "";
        using var saving = new CancellationTokenSource();
        _saving = saving;
        var (parsed, type, label) = (_parsed, KeyType, Label);
        var passphrase = Passphrase.Length > 0 ? Passphrase : null;
        try
        {
            var generates = Mode == NewKeyMode.Generate;
            var material = await SlowWork.RunAsync(
                () => generates ? KeyImport.Generate(type.Type, label.Trim(), passphrase) : KeyImport.Convert(parsed!, passphrase), saving.Token);
            var fallback = generates ? type.Title.Split(',')[0] + " key" : "Key";
            var item = KeyImport.ToItem(material, label.NonBlank() ?? fallback, _vaultId, SavesPassphrase ? passphrase : null);
            await Main.Store.SaveAsync(item);
            _created(item.Id);
        }
        catch (SshKeyException exception)
        {
            Error = KeyErrorText.For(exception);
        }
        catch (OperationCanceledException)
        {
            // "Cancel", or the panel was closed: nothing is saved.
        }
        finally
        {
            _saving = null;
            IsWorking = false;
            if (_isDisposed)
            {
                parsed?.Dispose(); // Closed meanwhile, by the user or by the saved key taking its place.
            }
        }
    }

    /// <summary>"Cancel" while a key is opened or generated. What was typed stays.</summary>
    public void CancelSaving() => _saving?.Cancel();

    protected override void Dispose(bool disposing)
    {
        _isDisposed = true;
        CancelSaving();
        if (disposing && !IsWorking)
        {
            _parsed?.Dispose();
        }

        base.Dispose(disposing);
    }

    internal static string TypeName(SshKeyAlgorithm algorithm) => algorithm switch
    {
        SshKeyAlgorithm.Ed25519 => "ED25519",
        SshKeyAlgorithm.Rsa => "RSA",
        _ => "ECDSA",
    };

    private static string FormatName(PrivateKeyFormat format) => format switch
    {
        PrivateKeyFormat.OpenSsh => "OpenSSH",
        PrivateKeyFormat.Pkcs1 => "PEM (PKCS#1)",
        PrivateKeyFormat.Sec1 => "PEM (SEC1)",
        PrivateKeyFormat.Pkcs8 => "PKCS#8",
        PrivateKeyFormat.Ppk2 => "PuTTY v2",
        PrivateKeyFormat.Ppk3 => "PuTTY v3",
        _ => throw new ArgumentOutOfRangeException(nameof(format)),
    };

    private void ClearInput()
    {
        Parse(null);
        _pastedKey = "";
        FileName = null;
        SavesPassphrase = false;
    }

    private void Parse(Func<ParsedPrivateKey>? read)
    {
        _parsed?.Dispose();
        _parsed = null;
        Passphrase = "";
        Error = "";
        try
        {
            _parsed = read?.Invoke();
        }
        catch (SshKeyException exception)
        {
            Error = KeyErrorText.For(exception);
        }

        foreach (var name in new[] { nameof(Summary), nameof(Fingerprint), nameof(NeedsPassphrase), nameof(ShowsPassphrase), nameof(CanSave) })
        {
            RaisePropertyChanged(name);
        }
    }
}
