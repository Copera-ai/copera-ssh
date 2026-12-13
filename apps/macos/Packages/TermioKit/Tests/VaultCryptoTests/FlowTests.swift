import CryptoKit
import Foundation
import Testing
@testable import VaultCrypto

/// End-to-end flows through the public API (fresh randomness, no vectors).
@Suite struct AccountFlowTests {
    @Test func setupThenRecoveryOnAnotherDevice() throws {
        let deviceA = try DeviceKey.generate(preferSecureEnclave: false)
        let setup = try AccountSetup.create(userId: Fixed.ownerId, deviceId: Fixed.deviceA, deviceKey: deviceA)
        let upload = setup.upload
        #expect(upload.bundle.identityPrivateWrap.count == 61 && upload.bundle.recoveryWrap.count == 61)
        #expect(upload.deviceGrant.wrap.count == 61 && upload.bundle.ownerProofHash.count == 32)

        let fromGrant = try DeviceGrant.open(
            wrap: upload.deviceGrant.wrap, approverPublicKey: upload.deviceGrant.approverPublicKey, deviceKey: deviceA, deviceId: Fixed.deviceA
        )
        #expect(try fromGrant.verify(bundle: upload.bundle, userId: Fixed.ownerId).publicKeyData == setup.identityKey.publicKeyData)

        let deviceD = try DeviceKey.generate(preferSecureEnclave: false)
        let typed = setup.recoveryKey.encoded.lowercased().replacingOccurrences(of: "-", with: " ")
        let recovered = try RecoveryPath.recover(
            recoveryKeyText: typed, bundle: upload.bundle, userId: Fixed.ownerId, deviceId: Fixed.deviceD, deviceKey: deviceD
        )
        #expect(recovered.accountKey.ownerProof == setup.accountKey.ownerProof)
        let reopened = try DeviceGrant.open(
            wrap: recovered.deviceGrant.wrap, approverPublicKey: recovered.deviceGrant.approverPublicKey, deviceKey: deviceD, deviceId: Fixed.deviceD
        )
        #expect(reopened.rawBytes == setup.accountKey.rawBytes)

        let other = RecoveryKey.generate()
        expectCryptoError("authentication") {
            _ = try RecoveryPath.recover(
                recoveryKeyText: other.encoded, bundle: upload.bundle, userId: Fixed.ownerId, deviceId: Fixed.deviceD, deviceKey: deviceD
            )
        }
        #expect(AccountSetup.confirmationGroups(using: SeededRandom(seed: 4)).count == 4)
    }

    @Test func verifyRejectsKeysOfAnotherAccount() throws {
        let mine = try AccountSetup.create(userId: Fixed.ownerId, deviceId: Fixed.deviceA, deviceKey: Fixed.deviceKey(Fixed.deviceKeyA))
        let theirs = try AccountSetup.create(userId: Fixed.ownerId, deviceId: Fixed.deviceA, deviceKey: Fixed.deviceKey(Fixed.deviceKeyA))
        expectCryptoError("authentication") { _ = try mine.accountKey.verify(bundle: theirs.upload.bundle, userId: Fixed.ownerId) }
    }
}

@Suite struct PairingFlowTests {
    struct Setup {
        let account = Fixed.accountKey()
        let device = Fixed.deviceKey(Fixed.deviceKeyD)
        let requester: PairingRequester
        let approver: PairingApprover

        init() throws {
            requester = try PairingRequester(deviceKey: device, random: SeededRandom(seed: 7))
            approver = try PairingApprover(
                requestId: Fixed.requestId, deviceId: Fixed.deviceD, devicePublicKey: requester.devicePublicKey, commitment: requester.commitment
            )
        }
    }

    @Test func happyPath() throws {
        let setup = try Setup()
        let (reveal, deviceSAS) = try setup.requester.receiveResponse(requestId: Fixed.requestId, approverPublicKey: setup.approver.approverPublicKey)
        let approverSAS = try setup.approver.receiveReveal(nonce: reveal)
        #expect(deviceSAS == approverSAS)
        let grant = try setup.approver.approve(
            accountKey: setup.account, refetchedDevicePublicKey: setup.requester.devicePublicKey, refetchedCommitment: setup.requester.commitment
        )
        #expect(try setup.requester.openGrant(grant, deviceId: Fixed.deviceD).rawBytes == Fixed.mk)
        expectCryptoError("invalid-input", "approve is single-shot") {
            _ = try setup.approver.approve(
                accountKey: setup.account, refetchedDevicePublicKey: setup.requester.devicePublicKey, refetchedCommitment: setup.requester.commitment
            )
        }
    }

    @Test func serverSubstitutingTheApproverKeyChangesTheSASAndFailsTheGrant() throws {
        let setup = try Setup()
        let attacker = EphemeralKey.generate()
        let (reveal, deviceSAS) = try setup.requester.receiveResponse(requestId: Fixed.requestId, approverPublicKey: attacker.publicKeyData)
        #expect(try setup.approver.receiveReveal(nonce: reveal) != deviceSAS)
        let grant = try setup.approver.approve(
            accountKey: setup.account, refetchedDevicePublicKey: setup.requester.devicePublicKey, refetchedCommitment: setup.requester.commitment
        )
        expectCryptoError("authentication", "D uses its locally kept E_pub, never the server echo") {
            _ = try setup.requester.openGrant(grant, deviceId: Fixed.deviceD)
        }
    }

    @Test func singleShotAndCommitmentChecks() throws {
        let setup = try Setup()
        expectCryptoError("commitment") { _ = try setup.approver.receiveReveal(nonce: Data(count: 32)) }
        let (reveal, _) = try setup.requester.receiveResponse(requestId: Fixed.requestId, approverPublicKey: setup.approver.approverPublicKey)
        expectCryptoError("invalid-input", "a second response is refused") {
            _ = try setup.requester.receiveResponse(requestId: Fixed.requestId, approverPublicKey: EphemeralKey.generate().publicKeyData)
        }
        _ = try setup.approver.receiveReveal(nonce: reveal)
        expectCryptoError("invalid-input", "a second reveal is refused") { _ = try setup.approver.receiveReveal(nonce: reveal) }
        expectCryptoError("commitment", "re-fetched request must match") {
            _ = try setup.approver.approve(
                accountKey: setup.account, refetchedDevicePublicKey: Fixed.publicKey(Fixed.deviceKeyA), refetchedCommitment: setup.requester.commitment
            )
        }
    }
}

@Suite struct MemberFlowTests {
    let owner = Fixed.identity(Fixed.identityOwner)
    let invitee = Fixed.identity(Fixed.identityInvitee)
    let ownerAccount = Fixed.accountKey()
    let inviteeAccount = Fixed.accountKey(Fixed.mkInvitee)

    func round(ownerSeesInviteeKey: Data? = nil) throws -> (InvitationInvitee, InvitationOwner) {
        let inviteeSide = try InvitationInvitee(
            inviteId: Fixed.inviteId, vaultId: Fixed.vaultId, ownerId: Fixed.ownerId, ownerPublicKey: owner.publicKeyData, identityKey: invitee
        )
        let ownerSide = try InvitationOwner(
            inviteId: Fixed.inviteId, vaultId: Fixed.vaultId, inviteeId: Fixed.inviteeId,
            inviteePublicKey: ownerSeesInviteeKey ?? invitee.publicKeyData, commitment: inviteeSide.commitment, identityKey: owner
        )
        return (inviteeSide, ownerSide)
    }

    @Test func inviteGrantAndOpen() throws {
        let (inviteeSide, ownerSide) = try round()
        let (reveal, inviteeCode) = try inviteeSide.receiveOwnerNonce(ownerSide.ownerNonce)
        #expect(try ownerSide.receiveInviteeNonce(reveal) == inviteeCode)
        let vault = try VaultSetup.create(owner: owner, ownerId: Fixed.ownerId)
        let (grant, memberPin) = try ownerSide.complete(vaultKey: vault.vaultKey, ownerId: Fixed.ownerId, accountKey: ownerAccount)
        #expect(memberPin.count == Pin.sealedSize)
        let ownerPin = try inviteeSide.confirmOwnerPin(accountKey: inviteeAccount)
        // The round is bound to Fixed.vaultId, so the grant is too (VK comes from the new vault).
        let fixedGrant = grant
        #expect(try Pin.open(memberPin, accountKey: ownerAccount, vaultId: Fixed.vaultId, subjectUserId: Fixed.inviteeId) == invitee.publicKeyData)
        #expect(grant.userId == Fixed.inviteeId && grant.granterId == Fixed.ownerId)
        let anchor = VaultTrustAnchor.ownerPin(ownerPin, ownerId: Fixed.ownerId, accountKey: inviteeAccount)
        let opened = try fixedGrant.open(vaultId: Fixed.vaultId, member: invitee, memberId: Fixed.inviteeId, trustAnchor: anchor)
        #expect(opened.rawBytes == vault.vaultKey.rawBytes)
        #expect(try vault.grant.open(vaultId: vault.vaultId, member: owner, memberId: Fixed.ownerId, trustAnchor: .selfGranted).rawBytes
            == vault.vaultKey.rawBytes)

        let noPin = VaultTrustAnchor.ownerPin(nil, ownerId: Fixed.ownerId, accountKey: inviteeAccount)
        expectCryptoError("untrusted-granter") {
            _ = try fixedGrant.open(vaultId: Fixed.vaultId, member: invitee, memberId: Fixed.inviteeId, trustAnchor: noPin)
        }
        let garbagePin = VaultTrustAnchor.ownerPin(Data([0x01, 0x02]), ownerId: Fixed.ownerId, accountKey: inviteeAccount)
        expectCryptoError("untrusted-granter", "a malformed pin does not open") {
            _ = try fixedGrant.open(vaultId: Fixed.vaultId, member: invitee, memberId: Fixed.inviteeId, trustAnchor: garbagePin)
        }
        let forgedPin = try Pin.seal(accountKey: ownerAccount, vaultId: Fixed.vaultId, subjectUserId: Fixed.ownerId, subjectPublicKey: owner.publicKeyData)
        let forged = VaultTrustAnchor.ownerPin(forgedPin, ownerId: Fixed.ownerId, accountKey: inviteeAccount)
        expectCryptoError("untrusted-granter") {
            _ = try fixedGrant.open(vaultId: Fixed.vaultId, member: invitee, memberId: Fixed.inviteeId, trustAnchor: forged)
        }
        let serverGrant = try VaultGrant.create(
            vaultKey: VaultKey.generate(keyVersion: 1), vaultId: Fixed.vaultId, granter: Fixed.identity(Fixed.deviceKeyA),
            granterId: Fixed.ownerId, memberId: Fixed.inviteeId, memberPublicKey: invitee.publicKeyData
        )
        expectCryptoError("untrusted-granter", "a VK granted by a key other than the pinned owner key") {
            _ = try serverGrant.open(vaultId: Fixed.vaultId, member: invitee, memberId: Fixed.inviteeId, trustAnchor: anchor)
        }
        expectCryptoError("untrusted-granter") {
            _ = try fixedGrant.open(vaultId: Fixed.vaultId, member: invitee, memberId: Fixed.inviteeId, trustAnchor: .selfGranted)
        }
    }

    @Test func substitutedInviteeKeyIsCaught() throws {
        let attacker = IdentityKey.generate()
        let (_, ownerSide) = try round(ownerSeesInviteeKey: attacker.publicKeyData)
        expectCryptoError("commitment") { _ = try ownerSide.receiveInviteeNonce(Data(count: 32)) }
        // Even with a matching commitment for the attacker key, the codes differ.
        let attackerSide = try InvitationInvitee(
            inviteId: Fixed.inviteId, vaultId: Fixed.vaultId, ownerId: Fixed.ownerId, ownerPublicKey: owner.publicKeyData, identityKey: attacker
        )
        let ownerView = try InvitationOwner(
            inviteId: Fixed.inviteId, vaultId: Fixed.vaultId, inviteeId: Fixed.inviteeId, inviteePublicKey: attacker.publicKeyData,
            commitment: attackerSide.commitment, identityKey: owner
        )
        let (honest, _) = try round()
        let (_, honestCode) = try honest.receiveOwnerNonce(ownerView.ownerNonce)
        let (attackerReveal, _) = try attackerSide.receiveOwnerNonce(ownerView.ownerNonce)
        #expect(try ownerView.receiveInviteeNonce(attackerReveal) != honestCode)
    }

    @Test func singleShotRule() throws {
        let (inviteeSide, ownerSide) = try round()
        expectCryptoError("invalid-input", "no pin before a code") { _ = try inviteeSide.confirmOwnerPin(accountKey: inviteeAccount) }
        expectCryptoError("invalid-input", "no grant before a code") {
            _ = try ownerSide.complete(vaultKey: Fixed.vaultKey(), ownerId: Fixed.ownerId, accountKey: ownerAccount)
        }
        let (reveal, _) = try inviteeSide.receiveOwnerNonce(ownerSide.ownerNonce)
        expectCryptoError("invalid-input", "no second nO after revealing") { _ = try inviteeSide.receiveOwnerNonce(Data(count: 32)) }
        _ = try ownerSide.receiveInviteeNonce(reveal)
        expectCryptoError("invalid-input") { _ = try ownerSide.receiveInviteeNonce(reveal) }
    }

    @Test func pinStatus() throws {
        let pin = try Pin.seal(accountKey: ownerAccount, vaultId: Fixed.vaultId, subjectUserId: Fixed.inviteeId, subjectPublicKey: invitee.publicKeyData)
        let pinned = try Pin.open(pin, accountKey: ownerAccount, vaultId: Fixed.vaultId, subjectUserId: Fixed.inviteeId)
        #expect(Pin.status(pinnedPublicKey: pinned, publishedPublicKey: invitee.publicKeyData) == .matches)
        #expect(Pin.status(pinnedPublicKey: pinned, publishedPublicKey: owner.publicKeyData) == .keyChanged)
    }

    @Test func keyVersionPolicy() throws {
        #expect(try KeyVersionPolicy.acceptGrant(keyVersion: 1, localMaxKeyVersion: nil) == 1)
        #expect(try KeyVersionPolicy.acceptGrant(keyVersion: 3, localMaxKeyVersion: 2) == 3)
        #expect(try KeyVersionPolicy.acceptGrant(keyVersion: 2, localMaxKeyVersion: 2) == 2)
        expectCryptoError("stale-key-version") { _ = try KeyVersionPolicy.acceptGrant(keyVersion: 1, localMaxKeyVersion: 2) }
        expectCryptoError("stale-key-version") { try KeyVersionPolicy.checkItem(itemKeyVersion: 1, vaultKeyVersion: 2) }
        expectCryptoError("stale-key-version") { try KeyVersionPolicy.checkWrite(vaultKey: Fixed.vaultKey(), localMaxKeyVersion: 2) }
        try KeyVersionPolicy.checkWrite(vaultKey: Fixed.vaultKey(Fixed.vkNext, 2), localMaxKeyVersion: 2)
    }

    /// §8.4: an item newer than the held grant is a distinct, non-error outcome; older is stale.
    @Test func itemNewerThanHeldGrant() throws {
        #expect(try KeyVersionPolicy.classifyItem(itemKeyVersion: 2, vaultKeyVersion: 2, localMaxKeyVersion: 2) == .openable)
        #expect(try KeyVersionPolicy.classifyItem(itemKeyVersion: 3, vaultKeyVersion: 2, localMaxKeyVersion: 2)
            == .awaitingNewerGrant(itemKeyVersion: 3))
        #expect(try KeyVersionPolicy.classifyItem(itemKeyVersion: 3, vaultKeyVersion: 3, localMaxKeyVersion: 2)
            == .awaitingNewerGrant(itemKeyVersion: 3))
        expectCryptoError("stale-key-version") { _ = try KeyVersionPolicy.classifyItem(itemKeyVersion: 1, vaultKeyVersion: 2, localMaxKeyVersion: 2) }
        expectCryptoError("stale-key-version") { _ = try KeyVersionPolicy.classifyItem(itemKeyVersion: 1, vaultKeyVersion: 1, localMaxKeyVersion: 2) }
        // The item cannot be opened with the held key: the caller must fetch the newer grant first.
        let held = ItemCipher(vaultId: Fixed.vaultId, vaultKey: Fixed.vaultKey())
        let newer = try ItemCipher(vaultId: Fixed.vaultId, vaultKey: Fixed.vaultKey(Fixed.vkNext, 2))
            .seal(ItemPlaintext(json: Data(#"{"kind":"host","address":"a"}"#.utf8)), itemId: Fixed.itemId)
        expectCryptoError("invalid-input") { _ = try held.open(newer) }
    }
}
