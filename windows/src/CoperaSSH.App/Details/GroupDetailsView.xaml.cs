using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Details;

/// <summary>Group details. Every edit saves itself.</summary>
public sealed partial class GroupDetailsView : UserControl
{
    internal GroupDetailsView(GroupDetailsModel model)
    {
        Model = model;
        InitializeComponent();
        ParentBox.Attach(model);
        Ssh.Attach(model);
        Loaded += (_, _) =>
        {
            if (model.IsDraft)
            {
                NameBox.Focus(FocusState.Programmatic);
            }
        };
        Unloaded += (_, _) => Bindings.StopTracking();
    }

    public GroupDetailsModel Model { get; }

    private void OnAddDefaults(object sender, RoutedEventArgs e) => Model.AddDefaults();
}
