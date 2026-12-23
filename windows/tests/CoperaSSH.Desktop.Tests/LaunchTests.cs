using System.Collections.ObjectModel;

namespace CoperaSSH.Desktop.Tests;

public sealed class LaunchTests
{
    [Fact]
    public void Reads_the_command_line()
    {
        var options = LaunchOptions.Parse(["--profile", "test-1", "--unknown", "--theme", "dark", "--size", "1000x700", "--demo"]);
        Assert.Equal(("test-1", AppTheme.Dark, (1000, 700), true), (options.Profile, options.Theme, options.WindowSize!.Value, options.IsDemo));
        Assert.Equal(new LaunchOptions(), LaunchOptions.Parse([]));
    }

    [Theory]
    [InlineData("../other")]
    [InlineData("")]
    [InlineData("a b")]
    public void A_bad_profile_never_falls_back_to_the_real_data(string name)
    {
        Assert.Throws<ArgumentException>(() => LaunchOptions.Parse(["--profile", name]));
        Assert.Throws<ArgumentException>(() => LaunchOptions.Parse(["--profile"]));
    }

    [Theory]
    [InlineData("https://api-dev.copera.ai")]
    [InlineData("https://api.copera.ai")]
    [InlineData("http://127.0.0.1:8130")]
    public void A_test_profile_can_use_another_server(string origin) =>
        Assert.Equal(origin, LaunchOptions.Parse(["--api", origin, "--profile", "test"]).Server?.Origin);

    [Theory]
    [InlineData("https://api.example.com", "test")]
    [InlineData("https://api.copera.ai.example.com", "test")]
    [InlineData("http://api.copera.ai", "test")]
    [InlineData("nonsense", "test")]
    [InlineData("https://api-dev.copera.ai", null)]
    public void The_sign_in_never_goes_to_a_server_of_someone_else(string origin, string? profile) =>
        Assert.Throws<ArgumentException>(() => LaunchOptions.Parse(profile is null ? ["--api", origin] : ["--profile", profile, "--api", origin]));

    [Fact]
    public void A_profile_has_its_own_folder()
    {
        var real = AppPaths.ForCurrentUser(null);
        Assert.EndsWith(" Data", real.DataRoot, StringComparison.Ordinal);
        Assert.Equal(Path.Combine(real.DataRoot, "profile-test"), AppPaths.ForCurrentUser("test").DataRoot);
    }

    [Fact]
    public void A_crash_report_leaves_out_messages_and_paths()
    {
        try
        {
            throw new InvalidOperationException("secret.example.com");
        }
        catch (InvalidOperationException exception)
        {
            var text = CrashLog.Format(exception, "1.2.3", DateTimeOffset.UnixEpoch);
            Assert.Contains("InvalidOperationException", text, StringComparison.Ordinal);
            Assert.DoesNotContain("secret", text, StringComparison.Ordinal);
            Assert.DoesNotContain(".cs", text, StringComparison.Ordinal);
        }
    }

    [Theory]
    [InlineData("abc", "abc")]
    [InlineData("abc", "cab")]
    [InlineData("abc", "bxd")]
    [InlineData("", "ab")]
    [InlineData("abcd", "")]
    public void A_list_on_screen_follows_the_wanted_one(string before, string after)
    {
        var list = new ObservableCollection<char>(before);
        CollectionSync.Update(list, [.. after], item => item);
        Assert.Equal(after, string.Concat(list));
    }
}
