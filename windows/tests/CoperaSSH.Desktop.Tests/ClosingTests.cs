using CoperaSSH.Core;
using CoperaSSH.Crypto;

namespace CoperaSSH.Desktop.Tests;

public sealed class ClosingTests
{
    [Fact]
    public void ClosingAsksOnlyWhenSeveralConnectionsWouldEnd() => Bench.Run(
        async bench =>
        {
            var dialogs = (FakeDialogs)bench.Main.Services.Dialogs;
            dialogs.Answer = DialogChoice.Cancel;
            Assert.True(await bench.Main.ConfirmCloseAsync());

            bench.Main.Connect(bench.HostNamed("nas").Id);
            bench.Main.Tabs.SetState(bench.Main.Tabs.Tabs[0].Id, SessionState.Connected);
            Assert.True(await bench.Main.ConfirmCloseAsync());
            Assert.Empty(dialogs.Asked);

            bench.Main.Connect(bench.HostNamed("nas").Id);
            bench.Main.Tabs.SetState(bench.Main.Tabs.Tabs[1].Id, SessionState.Connected);
            Assert.False(await bench.Main.ConfirmCloseAsync());
            Assert.Equal("2 connections will close.", Assert.Single(dialogs.Asked).Message);
            dialogs.Answer = DialogChoice.Primary;
            Assert.True(await bench.Main.ConfirmCloseAsync());
        },
        demo: true);
}
