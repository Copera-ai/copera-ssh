using System.ComponentModel;
using CoperaSSH.Core;
using CoperaSSH.Ssh;

namespace CoperaSSH.Desktop;

/// <summary>
/// A connection being opened, as the connecting screen shows it: a session tab or a pane of the SFTP tab. A change of
/// anything but the log raises a change of every property.
/// </summary>
public interface IConnectionScreen : INotifyPropertyChanged
{
    SessionTarget Target { get; }

    string Title { get; }

    /// <summary>What is opened and where, such as <c>SSH example.com</c>.</summary>
    string Endpoint { get; }

    PromptBroker Prompts { get; }

    ConnectionTrack Track { get; }

    /// <summary>Seconds until the next automatic attempt.</summary>
    int? ReconnectCountdown { get; }

    IReadOnlyList<string> LogLines { get; }

    /// <summary>No user name anywhere in the host's groups: ask for one.</summary>
    bool NeedsUsername { get; }

    /// <summary>The connection cannot start, or failed.</summary>
    FailureText? Failure { get; }

    /// <summary>The server's key is not the trusted one.</summary>
    HostKeyChange? HostKeyChange { get; }

    bool OffersLegacyAlgorithms { get; }

    /// <summary>The screen is wanted now.</summary>
    bool ShowsConnecting { get; }

    bool IsSavedHost => Target is SessionTarget.SavedHost;

    /// <summary>Connects with the host as it is in the vault now.</summary>
    Task StartAsync();

    /// <summary>The answer to <see cref="NeedsUsername"/>.</summary>
    Task ProvideUsernameAsync(string name, bool save);

    /// <summary>Answers a password or another question. A password is saved once the server accepted it.</summary>
    void Answer(string text, bool savePassword);

    void EnableLegacyAlgorithms();

    /// <summary>Forgets the trusted key. The new one is then asked about as any unknown key.</summary>
    Task ReplaceHostKeyAsync();

    /// <summary>The user gave up: closes the tab, or empties the pane.</summary>
    void Leave();
}
