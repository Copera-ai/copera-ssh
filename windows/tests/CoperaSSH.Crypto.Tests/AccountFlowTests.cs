namespace CoperaSSH.Crypto.Tests;

/// <summary>Account setup, recovery and pairing through the public API, with fresh randomness.</summary>
public class AccountFlowTests
{
    [Fact]
    public void Setup_then_recovery_on_another_device()
    {
        using var deviceA = SoftwareDeviceKey.Generate();
        var setup = AccountSetup.Create(Fixed.OwnerId, Fixed.DeviceA, deviceA);
        var bundle = setup.Upload.Bundle;
        var grant = setup.Upload.DeviceGrant;
        Assert.Equal((61, 61, 61), (bundle.IdentityPrivateWrap.Length, bundle.RecoveryWrap.Length, grant.Wrap.Length));
        using var fromGrant = DeviceGrant.Open(grant.Wrap, grant.ApproverPublicKey, deviceA, Fixed.DeviceA);
        Assert.Equal(setup.IdentityKey.PublicKey, fromGrant.Verify(bundle, Fixed.OwnerId).PublicKey);

        using var deviceD = SoftwareDeviceKey.Generate();
        var typed = setup.RecoveryKey.Encoded.ToLowerInvariant().Replace('-', ' ');
        var recovered = RecoveryPath.Recover(typed, bundle, Fixed.OwnerId, Fixed.DeviceD, deviceD);
        using var reopened = DeviceGrant.Open(recovered.DeviceGrant.Wrap, recovered.DeviceGrant.ApproverPublicKey, deviceD, Fixed.DeviceD);
        Assert.True(reopened.Export().ContentEquals(setup.AccountKey.Export()));

        using var other = RecoveryKey.Generate();
        Fixed.Fails("authentication", () => RecoveryPath.Recover(other.Encoded, bundle, Fixed.OwnerId, Fixed.DeviceD, deviceD));
        var rotated = RecoveryPath.Rotate(setup.AccountKey, Fixed.OwnerId);
        Assert.True(rotated.RecoveryKey.Unwrap(rotated.RecoveryWrap, Fixed.OwnerId).Export().ContentEquals(setup.AccountKey.Export()));
        Fixed.Fails("authentication", () => setup.RecoveryKey.Unwrap(rotated.RecoveryWrap, Fixed.OwnerId));
    }

    [Fact]
    public void Keys_of_another_account_are_refused()
    {
        using var device = SoftwareDeviceKey.Generate();
        var mine = AccountSetup.Create(Fixed.OwnerId, Fixed.DeviceA, device);
        var theirs = AccountSetup.Create(Fixed.OwnerId, Fixed.DeviceA, device);
        Fixed.Fails("authentication", () => mine.AccountKey.Verify(theirs.Upload.Bundle, Fixed.OwnerId));
        Fixed.Fails("authentication", () => mine.AccountKey.Verify(mine.Upload.Bundle, Fixed.InviteeId));
    }

    [Fact]
    public void Confirmation_groups_are_four_distinct_and_ascending()
    {
        HashSet<int> seen = [];
        for (var round = 0; round < 300; round++)
        {
            var groups = AccountSetup.ConfirmationGroups();
            Assert.Equal(4, groups.Count);
            Assert.Equal(groups.Distinct().Order(), groups);
            seen.UnionWith(groups);
        }

        Assert.Equal(Enumerable.Range(0, 13), seen.Order());
    }

    [Fact]
    public void Pairing_grants_the_account_key_once()
    {
        using var account = Fixed.Account();
        using var device = Fixed.DeviceKeyD();
        var (requester, approver) = Pair(device);
        var (reveal, deviceSas) = requester.ReceiveResponse(Fixed.RequestId, approver.ApproverPublicKey);
        Assert.Equal(deviceSas, approver.ReceiveReveal(reveal));
        var grant = approver.Approve(account, requester.DevicePublicKey, requester.Commitment);
        Assert.Equal(Fixed.Mk, requester.OpenGrant(grant, Fixed.DeviceD).Export().Span);
        Fixed.Fails("invalid-input", () => approver.Approve(account, requester.DevicePublicKey, requester.Commitment));
        Fixed.Fails("invalid-input", () => requester.OpenGrant(grant, Fixed.DeviceD));
    }

    [Fact]
    public void A_server_that_swaps_the_approver_key_changes_the_code_and_fails_the_grant()
    {
        using var account = Fixed.Account();
        using var device = Fixed.DeviceKeyD();
        var (requester, approver) = Pair(device);
        using var attacker = P256PrivateKey.Generate();
        var (reveal, deviceSas) = requester.ReceiveResponse(Fixed.RequestId, attacker.PublicKey);
        Assert.NotEqual(deviceSas, approver.ReceiveReveal(reveal));
        var grant = approver.Approve(account, requester.DevicePublicKey, requester.Commitment);
        Fixed.Fails("authentication", () => requester.OpenGrant(grant, Fixed.DeviceD));
    }

    [Fact]
    public void Pairing_steps_are_single_shot_and_bound_to_the_first_request()
    {
        using var account = Fixed.Account();
        using var device = Fixed.DeviceKeyD();
        using var otherDevice = Fixed.DeviceKeyA();
        var (requester, approver) = Pair(device);
        Fixed.Fails("commitment", () => approver.ReceiveReveal(new byte[32]));
        Fixed.Fails("invalid-input", () => approver.Approve(account, requester.DevicePublicKey, requester.Commitment));
        var (reveal, _) = requester.ReceiveResponse(Fixed.RequestId, approver.ApproverPublicKey);
        Fixed.Fails("invalid-input", () => requester.ReceiveResponse(Fixed.RequestId, otherDevice.PublicKey));
        approver.ReceiveReveal(reveal);
        Fixed.Fails("invalid-input", () => approver.ReceiveReveal(reveal));
        Fixed.Fails("commitment", () => approver.Approve(account, otherDevice.PublicKey, requester.Commitment));
        Fixed.Fails("commitment", () => approver.Approve(account, requester.DevicePublicKey, new byte[32]));
    }

    [Fact]
    public void The_in_memory_store_keeps_copies()
    {
        using var store = new InMemoryKeyStore();
        Assert.Null(store.LoadDeviceKey());
        Assert.Null(store.LoadAccountKey());
        using (var device = Fixed.DeviceKeyD())
        using (var account = Fixed.Account())
        {
            store.SaveDeviceKey(device);
            store.SaveAccountKey(new StoredAccountKey(Fixed.OwnerId, Fixed.DeviceD, account));
        }

        using var expected = Fixed.DeviceKeyD();
        Assert.Equal(expected.PublicKey, store.LoadDeviceKey()!.PublicKey);
        Assert.Equal(Fixed.Mk, store.LoadAccountKey()!.AccountKey.Export().Span);
        store.DeleteAll();
        Assert.Null(store.LoadDeviceKey());
        Assert.Null(store.LoadAccountKey());
    }

    private static (PairingRequester Requester, PairingApprover Approver) Pair(IDeviceKey device)
    {
        var requester = new PairingRequester(device);
        return (requester, new PairingApprover(Fixed.RequestId, Fixed.DeviceD, requester.DevicePublicKey, requester.Commitment));
    }
}
