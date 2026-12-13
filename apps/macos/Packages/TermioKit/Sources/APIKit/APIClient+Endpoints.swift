import Foundation

// Routes of `docs/api.md` (✱ = `X-Key-Proof` via `Request.proving`).

private struct ItemsBody<T: Decodable>: Decodable { var items: [T] }

private func segment(_ value: String) -> String {
    // Ids are hex / base64url; escape anything else so it stays one path segment.
    value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_"))) ?? value
}

extension APIClient {
    // MARK: Me and devices

    public func me() async throws -> APIUser {
        try await send(.get("me"))
    }

    public func updateMe(name: String) async throws -> APIUser {
        try await send(.json("PATCH", "me", body: ["name": name]))
    }

    public func devices() async throws -> [APIDevice] {
        try await send(.get("devices"))
    }

    public func deleteDevice(id: String) async throws {
        try await sendEmpty(Request(method: "DELETE", path: "devices/\(segment(id))"))
    }

    /// Revokes every session but this one; returns how many.
    public func signOutAllDevices() async throws -> Int {
        struct Response: Decodable { var revoked: Int }
        let response: Response = try await send(Request(method: "POST", path: "devices/sign-out-all"))
        return response.revoked
    }

    // MARK: Keys

    public func keyBundle() async throws -> APIKeyBundle? {
        do {
            return try await send(.get("keys/bundle"))
        } catch let error as APIError where error.status == 404 {
            return nil
        }
    }

    public func putKeyBundle(_ body: APIPutKeyBundleRequest, proof: Data) async throws -> APIKeyBundle {
        try await send(.json("PUT", "keys/bundle", body: body).proving(proof))
    }

    public func deviceKeys() async throws -> APIDeviceKeys {
        try await send(.get("keys/device"))
    }

    public func putDeviceKeys(publicKey: String, grant: APIDeviceGrant, proof: Data) async throws -> APIDeviceKeys {
        struct Body: Encodable { var publicKey: String; var grant: APIDeviceGrant }
        return try await send(.json("PUT", "keys/device", body: Body(publicKey: publicKey, grant: grant)).proving(proof))
    }

    public func putRecoveryWrap(_ recoveryWrap: String, proof: Data) async throws {
        try await sendEmpty(.json("PUT", "keys/recovery", body: ["recoveryWrap": recoveryWrap]).proving(proof))
    }

    public func identity(userId: String) async throws -> APIIdentity {
        try await send(.get("users/\(segment(userId))/identity"))
    }

    // MARK: Pairing

    public func createPairing(devicePublicKey: String, commitment: String) async throws -> APICreatedPairing {
        try await send(.json("POST", "keys/pairing", body: ["devicePublicKey": devicePublicKey, "commitment": commitment]))
    }

    public func openPairings() async throws -> [APIPairingRequest] {
        let response: ItemsBody<APIPairingRequest> = try await send(
            .get("keys/pairing", query: [URLQueryItem(name: "status", value: "open")])
        )
        return response.items
    }

    public func pairing(id: String) async throws -> APIPairingRequest {
        try await send(.get("keys/pairing/\(segment(id))"))
    }

    public func respondPairing(id: String, approverPublicKey: String) async throws -> APIPairingRequest {
        try await send(.json("POST", "keys/pairing/\(segment(id))/respond", body: ["approverPublicKey": approverPublicKey]))
    }

    public func revealPairing(id: String, nonce: String) async throws -> APIPairingRequest {
        try await send(.json("POST", "keys/pairing/\(segment(id))/reveal", body: ["nonce": nonce]))
    }

    public func approvePairing(id: String, wrap: String, proof: Data) async throws -> APIPairingRequest {
        try await send(.json("POST", "keys/pairing/\(segment(id))/approve", body: ["wrap": wrap]).proving(proof))
    }

    public func denyPairing(id: String) async throws -> APIPairingRequest {
        try await send(Request(method: "POST", path: "keys/pairing/\(segment(id))/deny"))
    }

    // MARK: Vaults and members

    public func vaults() async throws -> [APIVault] {
        try await send(.get("vaults"))
    }

    public func vault(id: String) async throws -> APIVault {
        try await send(.get("vaults/\(segment(id))"))
    }

    public func createVault(_ body: APICreateVaultRequest, proof: Data) async throws -> APIVault {
        try await send(.json("POST", "vaults", body: body).proving(proof))
    }

    public func renameVault(id: String, name: String) async throws -> APIVault {
        try await send(.json("PATCH", "vaults/\(segment(id))", body: ["name": name]))
    }

    public func deleteVault(id: String, proof: Data) async throws {
        try await sendEmpty(Request(method: "DELETE", path: "vaults/\(segment(id))").proving(proof))
    }

    public func members(vaultId: String) async throws -> [APIMember] {
        try await send(.get("vaults/\(segment(vaultId))/members"))
    }

    public func setRole(vaultId: String, userId: String, role: APIRole) async throws -> APIMember {
        try await send(.json("PATCH", "vaults/\(segment(vaultId))/members/\(segment(userId))", body: ["role": role]))
    }

    public func removeMember(vaultId: String, userId: String) async throws {
        try await sendEmpty(Request(method: "DELETE", path: "vaults/\(segment(vaultId))/members/\(segment(userId))"))
    }

    public func leaveVault(vaultId: String) async throws {
        try await sendEmpty(Request(method: "DELETE", path: "vaults/\(segment(vaultId))/members/me"))
    }

    public func grantMember(vaultId: String, userId: String, _ body: APIGrantMemberRequest, proof: Data) async throws -> APIMember {
        try await send(.json("POST", "vaults/\(segment(vaultId))/members/\(segment(userId))/grant", body: body).proving(proof))
    }

    public func putOwnerPin(vaultId: String, ownerPin: String, proof: Data) async throws -> APIMember {
        try await send(.json("PUT", "vaults/\(segment(vaultId))/members/me/pin", body: ["ownerPin": ownerPin]).proving(proof))
    }

    public func rotateVault(vaultId: String, _ body: APIRotateVaultRequest, proof: Data) async throws -> APIRotateVaultResponse {
        try await send(.json("POST", "vaults/\(segment(vaultId))/rotate", body: body).proving(proof))
    }

    // MARK: Invitations

    public func createInvite(vaultId: String, email: String, role: APIRole) async throws -> APIInvitation {
        struct Body: Encodable { var email: String; var role: APIRole }
        return try await send(.json("POST", "vaults/\(segment(vaultId))/invites", body: Body(email: email, role: role)))
    }

    public func invites() async throws -> APIInvites {
        try await send(.get("invites"))
    }

    public func invite(id: String) async throws -> APIInvitation {
        try await send(.get("invites/\(segment(id))"))
    }

    public func acceptInvite(id: String, commitment: String) async throws -> APIInvitation {
        try await send(.json("POST", "invites/\(segment(id))/accept", body: ["commitment": commitment]))
    }

    public func respondInvite(id: String, nonce: String) async throws -> APIInvitation {
        try await send(.json("POST", "invites/\(segment(id))/respond", body: ["nonce": nonce]))
    }

    public func revealInvite(id: String, nonce: String) async throws -> APIInvitation {
        try await send(.json("POST", "invites/\(segment(id))/reveal", body: ["nonce": nonce]))
    }

    public func restartInvite(id: String) async throws -> APIInvitation {
        try await send(Request(method: "POST", path: "invites/\(segment(id))/restart"))
    }

    public func declineInvite(id: String) async throws -> APIInvitation {
        try await send(Request(method: "POST", path: "invites/\(segment(id))/decline"))
    }

    public func cancelInvite(id: String) async throws -> APIInvitation {
        try await send(Request(method: "POST", path: "invites/\(segment(id))/cancel"))
    }

    // MARK: Items

    public func changes(vaultId: String, cursor: Int, limit: Int?) async throws -> APIChanges {
        var query = [URLQueryItem(name: "cursor", value: String(cursor))]
        if let limit { query.append(URLQueryItem(name: "limit", value: String(limit))) }
        return try await send(.get("vaults/\(segment(vaultId))/changes", query: query))
    }

    public func putItem(vaultId: String, itemId: String, _ body: APIPutItemRequest) async throws -> APIItemEnvelope {
        try await send(.json("PUT", "vaults/\(segment(vaultId))/items/\(segment(itemId))", body: body))
    }

    /// Writes a tombstone. The server reads `{ baseRev }` from the DELETE body.
    public func deleteItem(vaultId: String, itemId: String, baseRev: Int) async throws -> APIItemEnvelope {
        try await send(.json("DELETE", "vaults/\(segment(vaultId))/items/\(segment(itemId))", body: ["baseRev": baseRev]))
    }

    public func batch(vaultId: String, _ body: APIBatchRequest) async throws -> APIBatchResponse {
        try await send(.json("POST", "vaults/\(segment(vaultId))/items/batch", body: body))
    }
}
