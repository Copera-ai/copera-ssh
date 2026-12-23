using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;
using CoperaSSH.Sync;

namespace CoperaSSH.Desktop;

/// <summary>Who has access to the vault on screen, and what this user can do about it. UI thread only.</summary>
public sealed partial class SharingModel : ObservableObject
{
    private readonly MainModel _main;
    private ObjectId _vaultId;
    private IReadOnlyList<ApiAccessEntry> _entries = [];
    private IReadOnlyList<VaultMember> _members = [];
    private bool _isLoaded;
    private bool _isBusy;
    private string? _error;
    private string? _stoppedMove;

    internal SharingModel(MainModel main)
    {
        _main = main;
        _vaultId = main.Store.CurrentVaultId;
        main.Account.Notified += OnNotified;
        main.Account.StatusChanged += OnStatusChanged;
    }

    /// <summary>Anything but the lists below: the role of this user, the name of the vault.</summary>
    public event EventHandler? Changed;

    private static IDialogs DialogsOf(MainModel main) => main.Services.Dialogs;

    private SyncedVaultRepository? Repository => _main.Account.Repository;

    private Vault Vault => _main.Snapshot.Vault;

    public string VaultName => Vault.Name;

    /// <summary>A personal vault, or one of this PC, has nobody else.</summary>
    public bool IsAvailable => _main.Account.IsReady && Vault.Kind == VaultKind.Shared && Info is not null;

    public ApiVault? Info => Repository?.GetInfo(Vault.Id);

    /// <summary>Before someone hands over the vault key, there is only this user's own record.</summary>
    public bool IsPending => Info?.Me.State == ApiMemberState.Pending;

    public bool IsOwner => Info?.Me.Role == ApiRole.Owner;

    public bool CanManage => !IsPending && Info?.Me.Role.IsManagerOrAbove() == true;

    /// <summary>Managers are the owner's call.</summary>
    public IReadOnlyList<ApiRole> Roles => IsOwner ? [ApiRole.Manager, ApiRole.Editor, ApiRole.Viewer] : [ApiRole.Editor, ApiRole.Viewer];

    public IReadOnlyList<ApiAccessEntry> Entries
    {
        get => _entries;
        private set => SetProperty(ref _entries, value);
    }

    /// <summary>Everyone the entries reach, owner first.</summary>
    public IReadOnlyList<VaultMember> Members
    {
        get => _members;
        private set => SetProperty(ref _members, value);
    }

    public bool IsLoaded
    {
        get => _isLoaded;
        private set => SetProperty(ref _isLoaded, value);
    }

    public bool IsBusy
    {
        get => _isBusy;
        private set => SetProperty(ref _isBusy, value);
    }

    public string? Error
    {
        get => _error;
        set => SetProperty(ref _error, value);
    }

    /// <summary>A move the destination did not take, until the user has read it. One line for each pair of vaults.</summary>
    public string? StoppedMove
    {
        get => _stoppedMove;
        set => SetProperty(ref _stoppedMove, value);
    }

    public bool CanEdit(ApiAccessEntry entry)
    {
        ArgumentNullException.ThrowIfNull(entry);
        return CanManage && (IsOwner || entry.Role < ApiRole.Manager);
    }

    public static bool CanVerify(VaultMember member)
    {
        ArgumentNullException.ThrowIfNull(member);
        return member.KeyStatus is not (MemberKeyStatus.Me or MemberKeyStatus.NotSetUp);
    }

    public bool CanMakeOwner(VaultMember member)
    {
        ArgumentNullException.ThrowIfNull(member);
        return IsOwner && member.KeyStatus != MemberKeyStatus.Me && member.Member is { State: ApiMemberState.Active, Role: not ApiRole.Owner };
    }

    /// <summary>The screen opened, or another vault is on it.</summary>
    public Task LoadAsync()
    {
        if (_vaultId != Vault.Id)
        {
            _vaultId = Vault.Id;
            (Entries, Members, IsLoaded, Error) = ([], [], false, null);
            StopAdding();
        }

        return IsAvailable ? RunAsync(ReadAsync) : Task.CompletedTask;
    }

    public Task ChangeRoleAsync(ApiAccessEntry entry, ApiRole role)
    {
        ArgumentNullException.ThrowIfNull(entry);
        return entry.Role == role
            ? Task.CompletedTask
            : ChangeAsync((repository, vaultId) => repository.ChangeAccessAsync(vaultId, entry.PrincipalType, entry.PrincipalId, role));
    }

    public async Task RemoveAsync(ApiAccessEntry entry)
    {
        ArgumentNullException.ThrowIfNull(entry);
        var request = new ConfirmRequest($"Remove {entry.Name}?", SharingText.RemoveAccess(entry), "Remove") { IsDestructive = true };
        await AskAndChangeAsync(request, (repository, vaultId) => repository.RemoveAccessAsync(vaultId, entry.PrincipalType, entry.PrincipalId));
    }

    public async Task MakeOwnerAsync(VaultMember member)
    {
        ArgumentNullException.ThrowIfNull(member);
        var name = SharingText.NameOf(member.Member);
        var request = new ConfirmRequest(
            $"Make {name} the owner?",
            $"{name} becomes the owner of {VaultName}, and you stay a manager. Only the owner can add or remove managers and delete the vault.",
            "Make owner")
        { IsDestructive = true };
        await AskAndChangeAsync(request, (repository, vaultId) => repository.TransferOwnershipAsync(vaultId, member.Member.UserId));
    }

    public async Task ForgetKeyAsync(VaultMember member)
    {
        ArgumentNullException.ThrowIfNull(member);
        var name = SharingText.NameOf(member.Member);
        var request = new ConfirmRequest(
            $"Forget the security key of {name}?",
            $"{name}'s security key is not the one you accepted before. This should not happen, even when someone is removed and added again. "
            + $"Talk to {name} before you continue.", "Forget key")
        { IsDestructive = true };
        await AskAndChangeAsync(request, (repository, vaultId) => repository.ForgetSecurityKeyAsync(vaultId, member.Member.UserId));
    }

    public async Task RotateKeysAsync()
    {
        var request = new ConfirmRequest(
            "Change the vault's keys?",
            $"{VaultName} is encrypted again with new keys, which everyone with access gets. This happens by itself when someone loses access.",
            "Change keys");
        await AskAndChangeAsync(request, (repository, vaultId) => repository.RotateKeysAsync(vaultId));
    }

    public async Task LeaveAsync()
    {
        var (vaultId, name) = (Vault.Id, VaultName);
        var request = new ConfirmRequest(
            $"Leave {name}?", "You will no longer see it on any of your devices. An owner or manager has to add you again to get it back.", "Leave")
        { IsDestructive = true };
        if (await DialogsOf(_main).AskAsync(request) == DialogChoice.Primary)
        {
            await RunAsync(async repository =>
            {
                try
                {
                    await repository.LeaveAsync(vaultId);
                }
                catch (ApiException exception) when (exception.Code == ApiErrorCode.TeamMember)
                {
                    Error = $"You have access through {TeamNames(exception.TeamIds)}. Leave it in Copera, or ask an owner or manager to remove it "
                        + "from this vault.";
                }
                catch (ApiException exception) when (exception.Code == ApiErrorCode.OwnerCannotLeave)
                {
                    Error = $"You own {name}. Make someone else the owner before you leave.";
                }
            });
        }
    }

    public async Task CreateVaultAsync()
    {
        if ((await DialogsOf(_main).AskTextAsync("New shared vault", "Name", "", "Create"))?.NonBlank() is not { } name)
        {
            return;
        }

        Vault? created = null;
        await RunAsync(async repository => created = await repository.CreateSharedVaultAsync(name));
        if (created is not null)
        {
            await _main.Store.ReloadAsync();
            await _main.SwitchVaultAsync(created.Id);
            _main.ShowSection(VaultSection.Sharing);
        }
        else
        {
            await ReportAsync("The vault was not created");
        }
    }

    public async Task RenameVaultAsync()
    {
        var vault = Vault;
        if ((await DialogsOf(_main).AskTextAsync("Rename vault", "Name", vault.Name, "Rename"))?.NonBlank() is { } name && name != vault.Name)
        {
            await RunAsync(repository => repository.RenameVaultAsync(vault.Id, name));
            await ReportAsync("The vault was not renamed");
        }
    }

    public async Task DeleteVaultAsync()
    {
        var vault = Vault;
        var request = new ConfirmRequest(
            $"Delete {vault.Name}?",
            "The vault and every host, group and key in it is deleted for everyone who has access. This cannot be undone.", "Delete vault")
        { IsDestructive = true };
        if (await DialogsOf(_main).AskAsync(request) == DialogChoice.Primary)
        {
            await RunAsync(repository => repository.DeleteVaultAsync(vault.Id));
            await ReportAsync("The vault was not deleted");
        }
    }

    /// <summary>Asked from the vault menu, where no page shows <see cref="Error"/>.</summary>
    private async Task ReportAsync(string title)
    {
        if (Error is { } error && _main.Section != VaultSection.Sharing)
        {
            Error = null;
            await DialogsOf(_main).AskAsync(new ConfirmRequest(title, error, "OK") { HasCancel = false });
        }
    }

    private async Task AskAndChangeAsync(ConfirmRequest request, Func<SyncedVaultRepository, ObjectId, Task> change)
    {
        var vaultId = Vault.Id; // The answer may come after another vault is on screen.
        if (await DialogsOf(_main).AskAsync(request) == DialogChoice.Primary && Vault.Id == vaultId)
        {
            await ChangeAsync(change);
        }
    }

    private Task ChangeAsync(Func<SyncedVaultRepository, ObjectId, Task> change)
    {
        var vaultId = Vault.Id;
        return RunAsync(async repository =>
        {
            try
            {
                await change(repository, vaultId);
            }
            finally
            {
                await ReadAsync(repository); // Also after a refusal: what is shown may be old.
            }
        });
    }

    private async Task ReadAsync(SyncedVaultRepository repository)
    {
        var vaultId = Vault.Id;
        if (repository.GetInfo(vaultId) is null)
        {
            return; // Left or deleted.
        }

        var members = await repository.GetMembersAsync(vaultId);
        var entries = IsPending ? [] : await repository.GetAccessAsync(vaultId);
        if (vaultId == Vault.Id)
        {
            (Members, Entries, IsLoaded) = ([.. members.OrderByDescending(member => member.Member.Role == ApiRole.Owner)], entries, true);
            Changed?.Invoke(this, EventArgs.Empty);
        }
    }

    private async Task RunAsync(Func<SyncedVaultRepository, Task> work)
    {
        if (Repository is not { } repository)
        {
            return;
        }

        (IsBusy, Error) = (true, null);
        try
        {
            await work(repository);
        }
        catch (Exception exception) when (exception is not OutOfMemoryException)
        {
            Error = AccountText.Describe(exception);
        }
        finally
        {
            IsBusy = false;
        }
    }

    private void OnNotified(object? sender, SyncNotification notification)
    {
        switch (notification)
        {
            case SyncNotification.Membership { VaultId: var vaultId } when vaultId == Vault.Id:
                Reload();
                break;
            case SyncNotification.OwnerChanged { VaultId: var vaultId, OwnerId: var ownerId }:
                AnnounceOwner(vaultId, ownerId);
                Reload();
                break;
            case SyncNotification.MoveStopped { SourceId: var source, DestinationId: var destination }:
                var line = SharingText.MoveStopped(NameOf(source, "their vault"), NameOf(destination, "the other vault"));
                StoppedMove = StoppedMove is not { } before ? line : before.Split('\n').Contains(line) ? before : $"{before}\n{line}";
                break;
            case SyncNotification.Verification:
                Follow(ReadVerificationsAsync());
                Reload();
                break;
        }
    }

    /// <summary>After news from the server: nothing on screen says it is loading, and a failure waits for the next.</summary>
    private void Reload()
    {
        if (_main.Section == VaultSection.Sharing && IsAvailable && Repository is { } repository && !IsBusy)
        {
            Follow(ReadAsync(repository));
        }
    }

    /// <summary>Another vault may be on screen, or this one is no longer shared with this user.</summary>
    internal void FollowVault()
    {
        if (_vaultId != Vault.Id && _main.Section == VaultSection.Sharing)
        {
            Follow(LoadAsync());
        }
    }

    private string NameOf(ObjectId vaultId, string otherwise) =>
        _main.Store.Vaults.FirstOrDefault(vault => vault.Id == vaultId)?.Name ?? otherwise;

    private void AnnounceOwner(ObjectId vaultId, ObjectId? ownerId)
    {
        if (_main.Store.Vaults.FirstOrDefault(vault => vault.Id == vaultId) is { } vault)
        {
            var owner = vaultId == _vaultId ? Members.FirstOrDefault(member => member.Member.UserId == ownerId) : null;
            _main.Account.Notice = ownerId == _main.Account.User?.UserId ? $"You are now the owner of {vault.Name}."
                : owner is not null ? $"{SharingText.NameOf(owner.Member)} is now the owner of {vault.Name}."
                : $"{vault.Name} has a new owner.";
        }
    }

    private static async void Follow(Task task)
    {
        try
        {
            await task;
        }
        catch (Exception exception) when (exception is not OutOfMemoryException)
        {
            // Offline, or signed out meanwhile.
        }
    }

    private string TeamNames(IReadOnlyList<ObjectId> ids)
    {
        var names = Members.Where(member => member.KeyStatus == MemberKeyStatus.Me).SelectMany(member => member.Member.Sources)
            .Where(source => source.PrincipalType == ApiPrincipalType.Team && ids.Contains(source.PrincipalId)).Select(source => source.Name).ToList();
        return names.Count == 0 ? "a team" : string.Join(", ", names);
    }
}
