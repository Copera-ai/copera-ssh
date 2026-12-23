using CoperaSSH.Api;
using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Desktop;

/// <summary>A person or team of the workspace that can be given access.</summary>
/// <param name="Status">Why it cannot be added again; <c>null</c> when it can.</param>
public sealed record Candidate(ApiPrincipalType Type, ObjectId Id, string Name, string Detail, string? Status);

// "Add people or teams": a search in the directory of the workspace.
public sealed partial class SharingModel
{
    private static readonly TimeSpan TypingPause = TimeSpan.FromMilliseconds(250);

    private List<ApiDirectoryMember> _people = [];
    private List<ApiDirectoryTeam> _teams = [];
    private string? _peopleCursor;
    private string? _teamsCursor;
    private bool _isAdding;
    private bool _isSearching;
    private int _searches;
    private string? _query;

    public bool IsAdding
    {
        get => _isAdding;
        private set => SetProperty(ref _isAdding, value);
    }

    public bool IsSearching
    {
        get => _isSearching;
        private set => SetProperty(ref _isSearching, value);
    }

    /// <summary>For the next ones to add.</summary>
    public ApiRole NewRole { get; set; } = ApiRole.Editor;

    public bool HasMore => _peopleCursor is not null || _teamsCursor is not null;

    /// <summary>People, then teams.</summary>
    public IReadOnlyList<Candidate> Candidates =>
    [
        .. _people.Select(person => new Candidate(
            ApiPrincipalType.User, person.UserId, person.Name.NonBlank() ?? person.Email,
            person.HasKeys ? person.Email : $"{person.Email} · Not set up yet", StatusOf(ApiPrincipalType.User, person.UserId))),
        .. _teams.Select(team => new Candidate(
            ApiPrincipalType.Team, team.TeamId, team.Name, $"Team · {SharingText.People(team.MemberCount)}",
            StatusOf(ApiPrincipalType.Team, team.TeamId))),
    ];

    public Task StartAddingAsync()
    {
        (NewRole, IsAdding) = (ApiRole.Editor, true);
        return FindAsync("", TimeSpan.Zero);
    }

    public void StopAdding()
    {
        _searches++;
        (_people, _teams, _peopleCursor, _teamsCursor) = ([], [], null, null);
        (IsAdding, IsSearching) = (false, false);
    }

    /// <summary>As the user types: only the last search counts.</summary>
    public Task SearchAsync(string query) => FindAsync(query, TypingPause);

    public Task FindMoreAsync() => PerformSearchAsync(async (repository, search) =>
    {
        var people = _peopleCursor is null ? null : await repository.FindPeopleAsync(_query, _peopleCursor);
        var teams = _teamsCursor is null ? null : await repository.FindTeamsAsync(_query, _teamsCursor);
        if (search == _searches)
        {
            (_people, _teams) = ([.. _people, .. people?.Items ?? []], [.. _teams, .. teams?.Items ?? []]);
            (_peopleCursor, _teamsCursor) = (people?.NextCursor, teams?.NextCursor);
        }
    });

    public Task AddAsync(Candidate candidate)
    {
        ArgumentNullException.ThrowIfNull(candidate);
        return ChangeAsync((repository, vaultId) => repository.AddAccessAsync(vaultId, candidate.Type, candidate.Id, NewRole));
    }

    private Task FindAsync(string query, TimeSpan pause) => PerformSearchAsync(async (repository, search) =>
    {
        await Task.Delay(pause);
        if (search != _searches)
        {
            return;
        }

        var term = query.NonBlank();
        var people = await repository.FindPeopleAsync(term);
        var teams = await repository.FindTeamsAsync(term);
        if (search == _searches)
        {
            _query = term;
            (_people, _teams, _peopleCursor, _teamsCursor) = ([.. people.Items], [.. teams.Items], people.NextCursor, teams.NextCursor);
        }
    });

    private async Task PerformSearchAsync(Func<Sync.SyncedVaultRepository, int, Task> work)
    {
        if (Repository is not { } repository)
        {
            return;
        }

        var search = ++_searches;
        (IsSearching, Error) = (true, null);
        try
        {
            await work(repository, search);
        }
        catch (Exception exception) when (exception is not OutOfMemoryException)
        {
            if (search == _searches)
            {
                Error = AccountText.Describe(exception);
            }
        }
        finally
        {
            if (search == _searches)
            {
                IsSearching = false;
                RaisePropertyChanged(nameof(Candidates));
            }
        }
    }

    private string? StatusOf(ApiPrincipalType type, ObjectId id) =>
        type == ApiPrincipalType.User && Info?.OwnerId == id ? "Owner"
        : Entries.FirstOrDefault(entry => entry.PrincipalType == type && entry.PrincipalId == id) is { } entry ? SharingText.RoleOf(entry.Role)
        : null;
}
