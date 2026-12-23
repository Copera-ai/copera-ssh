using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Keys;

namespace CoperaSSH.Desktop;

/// <summary>What the passphrase card is doing.</summary>
public enum PassphraseEdit
{
    None,

    /// <summary>Adding or changing the passphrase of the key.</summary>
    Change,
    Remove,

    /// <summary>Saving the passphrase in the vault: it is checked against the key first.</summary>
    Save,
}

/// <summary>Key details: label, type, fingerprint, public key, and the passphrase.</summary>
public sealed class KeyDetailsModel : PanelModel
{
    private readonly ItemId _id;
    private string _label = "";
    private string _checkedKey = "";
    private bool? _isEncrypted;
    private PassphraseEdit _edit;
    private string _currentPassphrase = "";
    private string _newPassphrase = "";
    private string _repeatedPassphrase = "";
    private bool _savesNew;
    private string _error = "";
    private bool _isWorking;
    private CancellationTokenSource? _applying;

    public KeyDetailsModel(MainModel main, ItemId id)
        : base(main) => _id = id;

    public override string Title => "Key Details";

    public override ItemId? ItemId => _id;

    public override bool Exists => Main.Snapshot.HasKey(_id);

    public string Label
    {
        get => Shown(ref _label, Key.Label);
        set
        {
            _label = value;
            Main.Store.Update(Key with { Label = value });
        }
    }

    public string TypeName => Key.TypeDisplayName;

    public string Fingerprint => KeyImport.Fingerprint(Key.PublicKey) ?? "Not available";

    public string PublicKey => Key.PublicKey.Length > 0 ? Key.PublicKey : "Not available";

    public bool HasPublicKey => Key.PublicKey.Length > 0;

    // Passphrase

    /// <summary>False when the vault holds no readable private key.</summary>
    public bool HasPrivateKey => IsEncrypted is not null;

    public bool IsProtected => IsEncrypted == true;

    public string PassphraseStatus => IsEncrypted switch
    {
        null => "The private key is not available on this device.",
        false => "This key has no passphrase.",
        true when Key.Passphrase is null => "Protected by a passphrase. You will be asked for it when connecting.",
        true => "Protected by a passphrase, saved in this vault.",
    };

    public string ChangeTitle => IsProtected ? "Change…" : "Add passphrase…";

    /// <summary>The switch. Turning it off forgets the passphrase; turning it on asks for it.</summary>
    public bool IsPassphraseSaved
    {
        get => Key.Passphrase is not null;
        set
        {
            if (value == IsPassphraseSaved)
            {
                return;
            }

            if (value)
            {
                Begin(PassphraseEdit.Save);
            }
            else
            {
                _ = Main.Store.SaveAsync(Key with { Passphrase = null });
            }
        }
    }

    public PassphraseEdit Edit
    {
        get => _edit;
        private set
        {
            _edit = value;
            Refresh();
        }
    }

    public bool IsIdle => HasPrivateKey && Edit == PassphraseEdit.None;

    public bool ShowsProtectedActions => IsIdle && IsProtected;

    public bool IsEditing => Edit != PassphraseEdit.None;

    public bool AsksCurrent => IsEditing && IsProtected && (Key.Passphrase is null || Edit == PassphraseEdit.Save);

    public bool AsksNew => Edit == PassphraseEdit.Change;

    public string CurrentPassphrase
    {
        get => _currentPassphrase;
        set => SetInput(ref _currentPassphrase, value);
    }

    public string NewPassphrase
    {
        get => _newPassphrase;
        set => SetInput(ref _newPassphrase, value);
    }

    public string RepeatedPassphrase
    {
        get => _repeatedPassphrase;
        set => SetInput(ref _repeatedPassphrase, value);
    }

    public bool SavesNew
    {
        get => _savesNew;
        set => SetProperty(ref _savesNew, value);
    }

    public string ApplyTitle => Edit switch
    {
        PassphraseEdit.Remove => "Remove passphrase",
        PassphraseEdit.Save => "Save passphrase",
        _ => "Save",
    };

    public bool CanApply => IsEditing && !IsWorking && (!AsksCurrent || CurrentPassphrase.Length > 0)
        && (!AsksNew || (NewPassphrase.Length > 0 && NewPassphrase == RepeatedPassphrase));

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
            RaisePropertyChanged(nameof(CanApply));
        }
    }

    private KeyItem Key => Main.Snapshot.Find<KeyItem>(_id)
        ?? new KeyItem { Id = _id, VaultId = Main.Store.CurrentVaultId, Label = "", KeyType = "" };

    /// <summary>Parsed once per key text: the view asks for it several times on every change.</summary>
    private bool? IsEncrypted
    {
        get
        {
            var key = Key;
            if (_checkedKey != key.PrivateKey)
            {
                _checkedKey = key.PrivateKey;
                _isEncrypted = KeyImport.IsEncrypted(key);
            }

            return _isEncrypted;
        }
    }

    public void Begin(PassphraseEdit edit)
    {
        ClearInput();
        SavesNew = Key.Passphrase is not null;
        Edit = edit;
    }

    public void Cancel()
    {
        _applying?.Cancel(); // The key stays as it was.
        ClearInput();
        Edit = PassphraseEdit.None;
    }

    public async Task ApplyAsync()
    {
        if (!CanApply)
        {
            return;
        }

        IsWorking = true;
        Error = "";
        var (item, edit, saves) = (Key, Edit, SavesNew);
        var current = CurrentPassphrase.Length > 0 ? CurrentPassphrase : item.Passphrase;
        var replacement = NewPassphrase;
        using var applying = new CancellationTokenSource();
        _applying = applying;
        try
        {
            var updated = await SlowWork.RunAsync(
            () =>
            {
                switch (edit)
                {
                    case PassphraseEdit.Save:
                        KeyImport.Verify(item, current);
                        return item with { Passphrase = current };
                    case PassphraseEdit.Remove:
                        return KeyImport.ChangePassphrase(item, current, replacement: null, save: false);
                    default:
                        return KeyImport.ChangePassphrase(item, current, replacement, saves);
                }
            },
            applying.Token);
            _applying = null; // From here on it is saved.
            await Main.Store.SaveAsync(updated);
            Cancel();
        }
        catch (SshKeyException exception)
        {
            Error = KeyErrorText.For(exception);
        }
        catch (OperationCanceledException)
        {
        }
        finally
        {
            _applying = null;
            IsWorking = false;
        }
    }

    // Public key

    public void CopyPublicKey() => Main.Services.Shell.CopyText(Key.PublicKey);

    public async Task ExportPublicKeyAsync()
    {
        var key = Key;
        if (await Main.Services.Shell.PickSaveFileAsync(KeyImport.PublicKeyFileName(key.Label), "Public key", ".pub") is not { } path)
        {
            return;
        }

        try
        {
            await File.WriteAllTextAsync(path, key.PublicKey + "\n");
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException)
        {
            Main.Store.LastError = $"The public key could not be written to {Path.GetFileName(path)}.";
        }
    }

    protected override void Dispose(bool disposing)
    {
        ClearInput();
        base.Dispose(disposing);
    }

    private void ClearInput()
    {
        CurrentPassphrase = "";
        NewPassphrase = "";
        RepeatedPassphrase = "";
        Error = "";
    }

    private void SetInput(ref string field, string value)
    {
        SetProperty(ref field, value);
        RaisePropertyChanged(nameof(CanApply));
    }
}
