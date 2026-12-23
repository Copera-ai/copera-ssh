using CoperaSSH.App.Controls;
using CoperaSSH.Desktop;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace CoperaSSH.App.Sessions;

/// <summary>The steps of a connection as circles on a line; the one in progress has a ring around it.</summary>
public sealed partial class TrackView : UserControl
{
    private const double Node = 28;
    private const double Ring = 42;

    private ConnectionTrack? _shown;

    /// <summary>What opens in the end.</summary>
    internal string LastGlyph { get; set; } = Glyphs.Terminal;

    internal void Show(ConnectionTrack track)
    {
        if (track == _shown)
        {
            return;
        }

        _shown = track;
        var tint = Resource(track.IsFailed ? "TrackFailedStyle" : "TrackDoneStyle");
        var line = new Grid { Height = 4, Margin = new Thickness(Ring / 2, 0, Ring / 2, 0), VerticalAlignment = VerticalAlignment.Center };
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(track.Fill, GridUnitType.Star) });
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1 - track.Fill, GridUnitType.Star) });
        var rest = new Border { Style = Resource("TrackRestStyle") };
        Grid.SetColumn(rest, 1);
        line.Children.Add(new Border { Style = tint });
        line.Children.Add(rest);

        var nodes = new Grid { Height = Ring };
        nodes.Children.Add(line);
        for (var index = 0; index < track.Nodes.Count; index++)
        {
            var circle = Circle(track.Nodes[index], tint);
            circle.HorizontalAlignment = index == 0 ? HorizontalAlignment.Left
                : index == track.Nodes.Count - 1 ? HorizontalAlignment.Right : HorizontalAlignment.Center;
            nodes.Children.Add(circle);
        }

        Content = nodes;
        AutomationProperties.SetName(this, "Connection progress");
    }

    private Grid Circle(TrackNode node, Style tint)
    {
        var isPending = node.State == TrackState.Pending;
        var glyph = node.State == TrackState.Waiting && node.Step != TrackStep.HostKey ? Glyphs.Person : node.Step switch
        {
            TrackStep.Connect => Glyphs.Plug,
            TrackStep.HostKey => Glyphs.Fingerprint,
            _ => LastGlyph,
        };
        var circle = new Grid { Width = Ring, Height = Ring };
        circle.Children.Add(new Border
        {
            Width = Node, Height = Node, CornerRadius = new CornerRadius(Node / 2),
            Style = isPending ? Resource("TrackPendingStyle") : tint,
            Child = new FontIcon { Glyph = glyph, FontSize = 13, Style = Resource(isPending ? "TrackPendingGlyphStyle" : "TrackGlyphStyle") },
        });
        if (node.State == TrackState.Active)
        {
            circle.Children.Add(new ProgressRing { Width = Ring, Height = Ring, IsActive = true });
        }

        return circle;
    }

    private static Style Resource(string key) => (Style)Application.Current.Resources[key];
}
