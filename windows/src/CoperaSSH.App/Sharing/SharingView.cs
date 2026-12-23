using System.ComponentModel;
using CoperaSSH.Api;
using CoperaSSH.App.Account;
using CoperaSSH.App.Controls;
using CoperaSSH.Core;
using CoperaSSH.Desktop;
using CoperaSSH.Sync;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Sharing;

/// <summary>The people and teams of the vault: who was given access, and who has it because of that.</summary>
public sealed partial class SharingView : UserControl
{
    private const string AddLabel = "Add people or teams…";

    private readonly StackPanel _content = new() { Spacing = 16 };
    private readonly StackPanel _candidates = new() { Spacing = 4 };
    private readonly TextBox _query = new() { PlaceholderText = "Search people and teams" };
    private readonly ChoiceBox _newRole = new() { MinWidth = 120 };
    private readonly TextBlock _newRoleHint = GateParts.Text("", "SecondaryTextStyle");
    private readonly StackPanel _picker;
    private StackPanel? _pickerCard;
    private SharingModel? _model;

    public SharingView()
    {
        _picker = MakePicker();
        Content = new ScrollViewer { Content = new Grid { Padding = new Thickness(24), ColumnDefinitions = { new ColumnDefinition { MaxWidth = 720 } }, Children = { _content } } };
        AutomationProperties.SetName(_query, "Search people and teams");
        _query.TextChanged += (_, _) => Guarded.Run(() => _model!.IsAdding ? _model.SearchAsync(_query.Text) : Task.CompletedTask);
    }

    internal void Attach(SharingModel model)
    {
        _model = model;
        model.Changed += (_, _) => Refresh();
        model.PropertyChanged += OnModelChanged;
    }

    private void OnModelChanged(object? sender, PropertyChangedEventArgs change)
    {
        switch (change.PropertyName)
        {
            case nameof(SharingModel.IsAdding):
                _query.Text = "";
                Refresh();
                if (_model!.IsAdding)
                {
                    _query.Focus(FocusState.Programmatic);
                }
                else if (VisualTree.HasFocus(this))
                {
                    VisualTree.Find<Button>(this, button => AutomationProperties.GetName(button) == AddLabel)?.Focus(FocusState.Programmatic);
                }

                break;
            case nameof(SharingModel.Candidates) or nameof(SharingModel.IsSearching):
                PageParts.Redraw(this, DrawCandidates);
                break;
            case nameof(SharingModel.IsLoaded) or nameof(SharingModel.Error):
                Refresh();
                break;
        }
    }

    private void Refresh()
    {
        if (Visibility == Visibility.Visible && _model!.IsAvailable)
        {
            PageParts.Redraw(this, Draw);
        }
    }

    internal void Draw()
    {
        var model = _model!;
        // Taken out of the card it is known to be in: once that card is gone, Parent no longer tells, and adding fails.
        _pickerCard?.Children.Remove(_picker);
        _pickerCard = null;
        _content.Children.Clear();
        _content.Children.Add(PageParts.Title($"Share {model.VaultName}"));
        if (model.Error is { } error)
        {
            _content.Children.Add(new InfoBar { IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Error, Message = error });
        }

        if (!model.IsLoaded)
        {
            _content.Children.Add(GateParts.Text(model.Error is null ? "Loading…" : "The members could not be loaded.", "SecondaryTextStyle"));
        }
        else
        {
            if (!model.IsPending)
            {
                _content.Children.Add(AccessCard(model));
            }

            _content.Children.Add(MembersCard(model));
        }

        _content.Children.Add(VaultActions(model));
    }

    private StackPanel AccessCard(SharingModel model)
    {
        var card = PageParts.Card("People and teams with access");
        if (model.Entries.Count == 0)
        {
            card.Children.Add(GateParts.Text("Only the owner so far. Add people or teams to share this vault.", "SecondaryTextStyle"));
        }

        foreach (var entry in model.Entries)
        {
            card.Children.Add(PageParts.Row(
                entry.PrincipalType == ApiPrincipalType.Team ? Glyphs.People : Glyphs.Person, entry.Name, SharingText.Describe(entry),
                EntryActions(model, entry)));
        }

        if (model.IsAdding)
        {
            UpdatePicker(model);
            card.Children.Add(_picker);
            _pickerCard = card;
        }
        else if (model.CanManage)
        {
            card.Children.Add(PageParts.Action(AddLabel, AddLabel, () => Guarded.Run(model.StartAddingAsync), isPrimary: true));
        }

        return card;
    }

    private static IEnumerable<UIElement> EntryActions(SharingModel model, ApiAccessEntry entry)
    {
        if (!model.CanEdit(entry))
        {
            var role = GateParts.Text(SharingText.RoleOf(entry.Role), "SecondaryTextStyle");
            role.VerticalAlignment = VerticalAlignment.Center;
            return [role];
        }

        // Groups are shared by the whole app: with one name for all, only the last menu would show its choice.
        var menu = new MenuFlyout();
        foreach (var role in model.Roles)
        {
            var item = new RadioMenuFlyoutItem { Text = SharingText.RoleOf(role), GroupName = $"Role {entry.PrincipalType} {entry.PrincipalId}", IsChecked = role == entry.Role };
            ToolTipService.SetToolTip(item, SharingText.HintOf(role));
            item.Click += (_, _) => Guarded.Run(() => model.ChangeRoleAsync(entry, role));
            menu.Items.Add(item);
        }

        var choice = new DropDownButton { Content = SharingText.RoleOf(entry.Role), Flyout = menu, MinWidth = 104 };
        AutomationProperties.SetName(choice, $"Role of {entry.Name}: {SharingText.RoleOf(entry.Role)}");
        return [choice, PageParts.Action("Remove…", $"Remove {entry.Name}", () => Guarded.Run(() => model.RemoveAsync(entry)))];
    }

    // Adding

    /// <summary>Made once: what is typed, and the keyboard, survive the page being drawn again.</summary>
    private StackPanel MakePicker()
    {
        AutomationProperties.SetName(_newRole, "Role for those you add");
        _newRole.SelectionChanged += (_, _) =>
        {
            if (_model is { } model && _newRole.SelectedIndex >= 0)
            {
                model.NewRole = model.Roles[_newRole.SelectedIndex];
                _newRoleHint.Text = SharingText.HintOf(model.NewRole);
            }
        };
        Grid.SetColumn(_newRole, 1);
        return new StackPanel
        {
            Spacing = 8,
            Children =
            {
                new Grid { ColumnSpacing = 8, ColumnDefinitions = { new ColumnDefinition(), new ColumnDefinition { Width = GridLength.Auto } }, Children = { _query, _newRole } },
                _newRoleHint,
                new ScrollViewer { Content = _candidates, MaxHeight = 320 },
                PageParts.Action("Done", "Done adding", () => _model!.StopAdding()),
            },
        };
    }

    private void UpdatePicker(SharingModel model)
    {
        var role = model.NewRole; // Read first: new items clear the selection.
        _newRole.ItemsSource = model.Roles.Select(SharingText.RoleOf).ToList();
        _newRole.SelectedIndex = model.Roles.ToList().IndexOf(role);
        _newRoleHint.Text = SharingText.HintOf(role);
        DrawCandidates();
    }

    private void DrawCandidates()
    {
        var model = _model!;
        _candidates.Children.Clear();
        foreach (var candidate in model.Candidates)
        {
            UIElement end = candidate.Status is { } status
                ? GateParts.Text(status, "SecondaryTextStyle")
                : PageParts.Action("Add", $"Add {candidate.Name}", () => Guarded.Run(() => model.AddAsync(candidate)));
            _candidates.Children.Add(PageParts.Row(
                candidate.Type == ApiPrincipalType.Team ? Glyphs.People : Glyphs.Person, candidate.Name, candidate.Detail, end));
        }

        if (model.HasMore)
        {
            _candidates.Children.Add(PageParts.Action("Load more", "Load more", () => Guarded.Run(model.FindMoreAsync)));
        }

        if (_candidates.Children.Count == 0)
        {
            _candidates.Children.Add(GateParts.Text(model.IsSearching ? "Searching…" : "Nobody found.", "SecondaryTextStyle"));
        }
    }

    // Members

    private static StackPanel MembersCard(SharingModel model)
    {
        var card = PageParts.Card(
            $"Members ({model.Members.Count})",
            GateParts.Text(
                model.IsPending
                    ? $"You get the vault key when an owner or manager opens {AppBrand.Name}."
                    : $"Everyone the access above reaches. New people get the vault key when an owner or manager has {AppBrand.Name} open.",
                "SecondaryTextStyle"));
        foreach (var member in model.Members)
        {
            card.Children.Add(PageParts.Row(
                Glyphs.Person, SharingText.NameOf(member.Member), $"{member.Member.Email} · {SharingText.Describe(member)}", MemberActions(model, member)));
        }

        return card;
    }

    private static IEnumerable<UIElement> MemberActions(SharingModel model, VaultMember member)
    {
        var name = SharingText.NameOf(member.Member);
        if (SharingText.BadgeOf(member.KeyStatus) is { } badge)
        {
            var text = GateParts.Text(badge, member.KeyStatus == MemberKeyStatus.Verified ? "SuccessTextStyle" : "SecondaryTextStyle");
            text.VerticalAlignment = VerticalAlignment.Center;
            yield return text;
        }

        var menu = new MenuFlyout();
        if (SharingModel.CanVerify(member))
        {
            Add(member.KeyStatus == MemberKeyStatus.Verified ? "Verify again…" : "Verify…", () => model.VerifyAsync(member));
        }

        if (model.CanMakeOwner(member))
        {
            Add("Make owner…", () => model.MakeOwnerAsync(member));
        }

        if (member.CanForgetKey)
        {
            Add("Forget security key…", () => model.ForgetKeyAsync(member));
        }

        if (menu.Items.Count > 0)
        {
            var more = new Button { Content = new FontIcon { Glyph = Glyphs.More, FontSize = 16 }, Flyout = menu, Style = (Style)Application.Current.Resources["IconButtonStyle"] };
            AutomationProperties.SetName(more, $"Actions for {name}");
            ToolTipService.SetToolTip(more, $"Actions for {name}");
            yield return more;
        }

        void Add(string text, Func<Task> action)
        {
            var item = new MenuFlyoutItem { Text = text };
            item.Click += (_, _) => Guarded.Run(action);
            menu.Items.Add(item);
        }
    }

    private static StackPanel VaultActions(SharingModel model)
    {
        var card = PageParts.Card("Vault");
        var buttons = new List<UIElement>();
        if (model.CanManage)
        {
            Add("Rename…", "Rename the vault", model.RenameVaultAsync);
            Add("Change keys…", "Change the vault's keys", model.RotateKeysAsync);
        }

        Add(model.IsOwner ? "Delete vault…" : "Leave vault…", model.IsOwner ? "Delete the vault" : "Leave the vault", model.IsOwner ? model.DeleteVaultAsync : model.LeaveAsync);
        card.Children.Add(PageParts.Buttons(buttons));
        return card;

        void Add(string text, string name, Func<Task> action) => buttons.Add(PageParts.Action(text, name, () => Guarded.Run(action)));
    }
}
