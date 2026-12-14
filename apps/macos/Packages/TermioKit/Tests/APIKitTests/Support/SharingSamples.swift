import Foundation

// JSON samples of `docs/api-sharing.md` / `docs/api.md` (jsonc shapes, nulls included).

let sampleGrantJSON = #"""
{"userId":"u1","keyVersion":3,"granterId":"u0","ephemeralPublicKey":"E","wrap":"W"}
"""#

/// The caller's own record: active owner, grant present, no pin, no sources.
let sampleOwnMemberJSON = #"""
{"userId":"u1","name":"Ann","email":"ann@example.com","role":"owner","state":"active","sources":[],\#
"identityPublicKey":"IK1","joinedAt":"2026-01-01T00:00:00.000Z","grantedAt":"2026-01-01T00:00:00.000Z",\#
"grant":\#(sampleGrantJSON),"pin":null}
"""#

/// Another member: pending via a team and a direct entry, no key bundle yet, with a TOFU pin.
let samplePendingMemberJSON = #"""
{"userId":"u2","name":"Bob","email":"bob@example.com","role":"editor","state":"pending",\#
"sources":[{"principalType":"team","principalId":"t1","name":"Ops","role":"editor"},\#
{"principalType":"user","principalId":"u2","name":"Bob","role":"viewer"}],\#
"identityPublicKey":null,"joinedAt":"t","grantedAt":null,"grant":null,\#
"pin":{"kind":"tofu","pin":"PIN","updatedAt":"t"}}
"""#

let sampleVaultJSON = #"""
{"id":"v1","name":"Team","kind":"shared","ownerId":"u1","keyVersion":3,"changeSeq":42,"rotationPending":true,\#
"memberCount":2,"pendingCount":1,"createdAt":"t0","updatedAt":"t1","me":\#(sampleOwnMemberJSON)}
"""#

let sampleAccessUserJSON = #"""
{"principalType":"user","principalId":"u2","name":"Bob","role":"viewer","memberCount":null,"addedBy":"u1","addedAt":"t"}
"""#

let sampleAccessTeamJSON = #"""
{"principalType":"team","principalId":"t1","name":"Ops","role":"manager","memberCount":12,"addedBy":"u1","addedAt":"t"}
"""#

/// Fresh verification: everything optional still `null`.
let sampleVerificationJSON = #"""
{"id":"x1","vaultId":"v1","vaultName":"Team","initiatorId":"u1","initiatorName":"Ann",\#
"responderId":"u2","responderName":"Bob","initiatorPublicKey":"IK1","responderPublicKey":null,"round":1,\#
"commitment":null,"initiatorNonce":null,"responderNonce":null,"initiatorConfirmed":false,"responderConfirmed":false,\#
"status":"pending","createdAt":"t0","expiresAt":"t7","roundExpiresAt":null}
"""#

/// Revealed verification on round 2: every field set.
let sampleRevealedVerificationJSON = #"""
{"id":"x2","vaultId":"v1","vaultName":"Team","initiatorId":"u2","initiatorName":"Bob",\#
"responderId":"u1","responderName":"Ann","initiatorPublicKey":"IK2","responderPublicKey":"IK1","round":2,\#
"commitment":"C","initiatorNonce":"NO","responderNonce":"NI","initiatorConfirmed":true,"responderConfirmed":false,\#
"status":"revealed","createdAt":"t0","expiresAt":"t7","roundExpiresAt":"t1"}
"""#

let samplePinJSON = #"{"kind":"verified","pin":"PIN","updatedAt":"t"}"#
