import Foundation

// Routes of `docs/api.md` and `docs/api-sharing.md` (✱ = `X-Key-Proof` via `Request.proving`).

private struct ItemsBody<T: Decodable>: Decodable { var items: [T] }

private struct RoundNonce: Encodable { var round: Int; var nonce: String }

private func segment(_ value: String) -> String {
    // Ids are hex / base64url; escape anything else so it stays one path segment.
    value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_"))) ?? value
}

extension APIClient {
    // MARK: Session and devices

    public func currentSession() async throws -> APISession {
        try await send(.get("session"))
    }

    public func bindDevice(_ body: APIBindDeviceRequest) async throws -> APIDevice {
        try await send(.json("POST", "devices", body: body))
    }

    public func devices() async throws -> [APIDevice] {
        let response: ItemsBody<APIDevice> = try await send(.get("devices"))
        return response.items
    }

    public func deleteDevice(id: String) async throws {
        try await sendEmpty(Request(method: "DELETE", path: "devices/\(segment(id))"))
    }

    public func signOutOtherDevices() async throws {
        try await sendEmpty(Request(method: "POST", path: "devices/sign-out-others"))
    }

    // MARK: Keys

    public func keyBundle() async throws -> APIKeyBundle? {
        do {
            return try await send(.get("keys/bundle"))
        } catch let error as APIError where error.status == 404 || error.code == .notFound || error.code == .keysNotSetUp {
            // Copera has no 404: "no bundle yet" is `400 NOT_FOUND` (or `KEYS_NOT_SET_UP`).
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

    // MARK: Vaults

    public func vaults() async throws -> [APIVault] {
        let response: ItemsBody<APIVault> = try await send(.get("vaults"))
        return response.items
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

    public func rotateVault(vaultId: String, _ body: APIRotateVaultRequest, proof: Data) async throws -> APIRotateVaultResponse {
        try await send(.json("POST", "vaults/\(segment(vaultId))/rotate", body: body).proving(proof))
    }

    public func transferOwnership(vaultId: String, to userId: String, proof: Data) async throws -> APIVault {
        try await send(.json("POST", "vaults/\(segment(vaultId))/owner", body: ["userId": userId]).proving(proof))
    }

    // MARK: Access

    public func access(vaultId: String) async throws -> [APIAccessEntry] {
        let response: ItemsBody<APIAccessEntry> = try await send(.get("vaults/\(segment(vaultId))/access"))
        return response.items
    }

    public func putAccess(vaultId: String, _ body: APIPutAccessRequest, proof: Data) async throws -> APIAccessEntry {
        try await send(.json("PUT", "vaults/\(segment(vaultId))/access", body: body).proving(proof))
    }

    public func updateAccess(
        vaultId: String, principalType: APIPrincipalType, principalId: String, role: APIRole, proof: Data
    ) async throws -> APIAccessEntry {
        let path = "vaults/\(segment(vaultId))/access/\(principalType.rawValue)/\(segment(principalId))"
        return try await send(.json("PATCH", path, body: ["role": role]).proving(proof))
    }

    public func deleteAccess(vaultId: String, principalType: APIPrincipalType, principalId: String) async throws {
        let path = "vaults/\(segment(vaultId))/access/\(principalType.rawValue)/\(segment(principalId))"
        try await sendEmpty(Request(method: "DELETE", path: path))
    }

    // MARK: Members, grants, pins

    public func members(vaultId: String) async throws -> [APIMember] {
        let response: ItemsBody<APIMember> = try await send(.get("vaults/\(segment(vaultId))/members"))
        return response.items
    }

    public func grantMember(vaultId: String, userId: String, grant: APIVaultGrant, proof: Data) async throws -> APIMember {
        struct Body: Encodable { var grant: APIVaultGrant }
        let path = "vaults/\(segment(vaultId))/members/\(segment(userId))/grant"
        return try await send(.json("POST", path, body: Body(grant: grant)).proving(proof))
    }

    public func putPin(vaultId: String, subjectId: String, kind: APIPinKind, pin: String, proof: Data) async throws -> APIPin {
        struct Body: Encodable { var kind: APIPinKind; var pin: String }
        let path = "vaults/\(segment(vaultId))/pins/\(segment(subjectId))"
        return try await send(.json("PUT", path, body: Body(kind: kind, pin: pin)).proving(proof))
    }

    public func leaveVault(vaultId: String) async throws {
        try await sendEmpty(Request(method: "DELETE", path: "vaults/\(segment(vaultId))/members/me"))
    }

    // MARK: Directory

    public func directoryMembers(query: String?, cursor: String?, limit: Int?) async throws -> APIPage<APIDirectoryMember> {
        try await send(.get("directory/members", query: Self.pageQuery(query, cursor, limit)))
    }

    public func directoryTeams(query: String?, cursor: String?, limit: Int?) async throws -> APIPage<APIDirectoryTeam> {
        try await send(.get("directory/teams", query: Self.pageQuery(query, cursor, limit)))
    }

    private static func pageQuery(_ query: String?, _ cursor: String?, _ limit: Int?) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        if let query, !query.isEmpty { items.append(URLQueryItem(name: "query", value: query)) }
        if let cursor, !cursor.isEmpty { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        if let limit { items.append(URLQueryItem(name: "limit", value: String(limit))) }
        return items
    }

    // MARK: Verifications

    public func createVerification(vaultId: String, userId: String) async throws -> APIVerification {
        try await send(.json("POST", "vaults/\(segment(vaultId))/verifications", body: ["userId": userId]))
    }

    public func verifications() async throws -> APIVerifications {
        try await send(.get("verifications"))
    }

    public func verification(id: String) async throws -> APIVerification {
        try await send(.get("verifications/\(segment(id))"))
    }

    public func acceptVerification(id: String, commitment: String) async throws -> APIVerification {
        try await send(.json("POST", "verifications/\(segment(id))/accept", body: ["commitment": commitment]))
    }

    public func respondVerification(id: String, round: Int, nonce: String) async throws -> APIVerification {
        try await send(.json("POST", "verifications/\(segment(id))/respond", body: RoundNonce(round: round, nonce: nonce)))
    }

    public func revealVerification(id: String, round: Int, nonce: String) async throws -> APIVerification {
        try await send(.json("POST", "verifications/\(segment(id))/reveal", body: RoundNonce(round: round, nonce: nonce)))
    }

    public func confirmVerification(id: String, round: Int, pin: String, proof: Data) async throws -> APIVerification {
        struct Body: Encodable { var round: Int; var pin: String }
        return try await send(.json("POST", "verifications/\(segment(id))/confirm", body: Body(round: round, pin: pin)).proving(proof))
    }

    public func restartVerification(id: String) async throws -> APIVerification {
        try await send(Request(method: "POST", path: "verifications/\(segment(id))/restart"))
    }

    public func declineVerification(id: String) async throws -> APIVerification {
        try await send(Request(method: "POST", path: "verifications/\(segment(id))/decline"))
    }

    public func cancelVerification(id: String) async throws -> APIVerification {
        try await send(Request(method: "POST", path: "verifications/\(segment(id))/cancel"))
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
