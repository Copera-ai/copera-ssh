namespace CoperaSSH.Core.Tests;

public class ThemeTests
{
    [Fact]
    public void The_catalog_is_complete()
    {
        Assert.Equal(7, TerminalTheme.Catalog.Select(theme => theme.Id).Distinct().Count());
        Assert.All(TerminalTheme.Catalog, theme => Assert.Equal(16, theme.Ansi.Count));
        Assert.Equal(["solarized-light"], TerminalTheme.Catalog.Where(theme => !theme.IsDark).Select(theme => theme.Id));
    }

    [Fact]
    public void An_unknown_theme_falls_back_to_the_default()
    {
        Assert.Equal(TerminalTheme.DefaultId, TerminalTheme.Named(null).Id);
        Assert.Equal(TerminalTheme.DefaultId, TerminalTheme.Named("no-such-theme").Id);
        Assert.Same(TerminalTheme.Nord, TerminalTheme.Named("nord"));
    }

    [Theory]
    [InlineData("#000000", "#000000")]
    [InlineData("1a2b3c", "#1A2B3C")]
    [InlineData("#282A36", "#282A36")]
    public void Colours_round_trip(string text, string expected) => Assert.Equal(expected, ThemeColor.Parse(text)!.Value.ToString());

    [Theory]
    [InlineData("")]
    [InlineData("#")]
    [InlineData("#12345")]
    [InlineData("#1234567")]
    [InlineData("#GGGGGG")]
    [InlineData("##12345")]
    [InlineData("+FFFFF")]
    [InlineData("#-00000")]
    [InlineData(" 12345")]
    public void Malformed_colours_are_refused(string text) => Assert.Null(ThemeColor.Parse(text));

    [Fact]
    public void A_theme_with_bad_colours_stays_readable()
    {
        var theme = new TerminalTheme("x", "X", "bad", "bad", "bad", "#010203", [.. Enumerable.Repeat("bad", 16)]);
        Assert.Equal("#000000 #FFFFFF #FFFFFF #010203", $"{theme.Background} {theme.Foreground} {theme.Cursor} {theme.Selection}");
        Assert.All(theme.Ansi, color => Assert.Equal("#808080", color.ToString()));
        Assert.Equal((0, 1), (new ThemeColor(0, 0, 0).Luminance, Math.Round(new ThemeColor(255, 255, 255).Luminance, 4)));
    }
}
