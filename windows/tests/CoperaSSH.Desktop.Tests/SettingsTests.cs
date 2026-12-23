namespace CoperaSSH.Desktop.Tests;

public sealed class SettingsTests
{
    [Theory]
    [InlineData("""{"theme":"dark"}""")]
    [InlineData("""{"theme":"dark","terminal":null}""")]
    [InlineData("""{"theme":"dark","terminal":{},"unknown":1}""")]
    public void A_file_of_an_older_version_gets_the_defaults_of_what_it_misses(string json) =>
        Assert.Equal(new AppSettings { Theme = AppTheme.Dark }, Read(json));

    [Fact]
    public void One_stored_terminal_setting_keeps_the_others()
    {
        var expected = new AppSettings();
        Assert.Equal(expected with { Terminal = expected.Terminal with { FontSize = 18 } }, Read("""{"terminal":{"fontSize":18}}"""));
    }

    [Theory]
    [InlineData("[]")]
    [InlineData("not json")]
    [InlineData("""{"terminal":{"fontSize":"big"}}""")]
    public void A_broken_file_gives_the_defaults(string json) => Assert.Equal(new AppSettings(), Read(json));

    private static AppSettings Read(string json)
    {
        using var folder = new TemporaryFolder();
        var path = Path.Combine(folder.Path, "settings.json");
        File.WriteAllText(path, json);
        return new SettingsStore(path).Current;
    }
}
