using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Desktop;

/// <summary>What the panel at the right edits. Every change is saved on its own, a moment later.</summary>
public abstract class PanelModel : ObservableObject, IDisposable
{
    protected PanelModel(MainModel main) => Main = main;

    public MainModel Main { get; }

    public abstract string Title { get; }

    /// <summary>The item on screen, also while it is only a draft; <c>null</c> for a form without one.</summary>
    public virtual ItemId? ItemId => null;

    /// <summary>False once the item is gone: the panel then closes.</summary>
    public virtual bool Exists => true;

    public SaveStatus Status => ItemId is { } id ? Main.Store.SaveStatuses.GetValueOrDefault(id) : SaveStatus.Idle;

    public string VaultName => Main.Snapshot.Vault.Name;

    /// <summary>The vault changed: tell the view to read everything again.</summary>
    public virtual void Refresh() => RaisePropertyChanged("");

    public void RefreshStatus() => RaisePropertyChanged(nameof(Status));

    public void Dispose()
    {
        Dispose(disposing: true);
        GC.SuppressFinalize(this);
    }

    protected virtual void Dispose(bool disposing)
    {
    }

    /// <summary>
    /// The text of a field. What is stored may be a trimmed copy of what was typed: showing that one would eat the space the
    /// user has just typed between two words.
    /// </summary>
    protected static string Shown(ref string typed, string? stored)
    {
        if (typed.NonBlank() != stored.NonBlank())
        {
            typed = stored ?? "";
        }

        return typed;
    }
}
