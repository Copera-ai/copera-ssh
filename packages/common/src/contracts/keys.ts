import { z } from "zod";

import {
  commitmentB64,
  hashB64,
  nonceB64,
  publicKeyB64,
  wrapB64,
} from "./primitives.js";

/** docs/E2E.md §12.1–12.2. ✱ routes need `X-Key-Proof: b64url(ownerProof)`. */
export const KEY_PROOF_HEADER = "x-key-proof";

export const deviceGrantSchema = z.object({
  approverPublicKey: publicKeyB64,
  wrap: wrapB64,
});
export type DeviceGrant = z.infer<typeof deviceGrantSchema>;

export interface KeyBundle {
  identityPublicKey: string;
  identityPrivateWrap: string;
  recoveryWrap: string;
  ownerProofHash: string;
  createdAt: string;
}

/** PUT /keys/bundle ✱ — first setup only (409 KEYS_EXIST afterwards). */
export const putKeyBundleRequestSchema = z.object({
  identityPublicKey: publicKeyB64,
  identityPrivateWrap: wrapB64,
  recoveryWrap: wrapB64,
  ownerProofHash: hashB64,
  devicePublicKey: publicKeyB64,
  deviceGrant: deviceGrantSchema,
});
export type PutKeyBundleRequest = z.infer<typeof putKeyBundleRequestSchema>;

export interface DeviceKeys {
  deviceId: string;
  publicKey: string | null;
  grant: DeviceGrant | null;
}

/** PUT /keys/device ✱ — the calling device grants itself (recovery-key path). */
export const putDeviceKeysRequestSchema = z.object({
  publicKey: publicKeyB64,
  grant: deviceGrantSchema,
});
export type PutDeviceKeysRequest = z.infer<typeof putDeviceKeysRequestSchema>;

/** PUT /keys/recovery ✱ */
export const putRecoveryRequestSchema = z.object({ recoveryWrap: wrapB64 });
export type PutRecoveryRequest = z.infer<typeof putRecoveryRequestSchema>;

/** GET /users/:id/identity */
export interface UserIdentity {
  userId: string;
  identityPublicKey: string;
}

export const PAIRING_STATUSES = [
  "pending",
  "responded",
  "revealed",
  "approved",
  "denied",
  "expired",
] as const;
export type PairingStatus = (typeof PAIRING_STATUSES)[number];

export const createPairingRequestSchema = z.object({
  devicePublicKey: publicKeyB64,
  commitment: commitmentB64,
});
export type CreatePairingRequest = z.infer<typeof createPairingRequestSchema>;

export interface CreatePairingResponse {
  id: string;
  expiresAt: string;
}

export const respondPairingRequestSchema = z.object({
  approverPublicKey: publicKeyB64,
});
export type RespondPairingRequest = z.infer<typeof respondPairingRequestSchema>;

export const revealPairingRequestSchema = z.object({ nonce: nonceB64 });
export type RevealPairingRequest = z.infer<typeof revealPairingRequestSchema>;

export const approvePairingRequestSchema = z.object({ wrap: wrapB64 });
export type ApprovePairingRequest = z.infer<typeof approvePairingRequestSchema>;

export const pairingListQuerySchema = z.object({
  status: z.literal("open").optional(),
});

/** GET /keys/pairing/:id, items of GET /keys/pairing, SSE `pairing`. */
export interface PairingRequest {
  id: string;
  deviceId: string;
  deviceName: string;
  devicePublicKey: string;
  commitment: string;
  approverDeviceId: string | null;
  approverPublicKey: string | null;
  nonce: string | null;
  grant: DeviceGrant | null;
  status: PairingStatus;
  expiresAt: string;
}

export interface PairingList {
  items: PairingRequest[];
}
