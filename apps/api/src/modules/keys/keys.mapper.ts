import type {
  DeviceGrant,
  KeyBundle as KeyBundleDto,
  PairingRequest as PairingDto,
  PairingStatus,
} from "@termio/common";
import type { Types } from "mongoose";

import type { IKeyBundle } from "../../models/KeyBundle.model.js";
import type { IPairingRequest } from "../../models/PairingRequest.model.js";

export type PairingDoc = IPairingRequest & { _id: Types.ObjectId };

export function toKeyBundle(doc: IKeyBundle): KeyBundleDto {
  return {
    identityPublicKey: doc.identityPublicKey,
    identityPrivateWrap: doc.identityPrivateWrap,
    recoveryWrap: doc.recoveryWrap,
    ownerProofHash: doc.ownerProofHash,
    createdAt: (doc.createdAt ?? new Date()).toISOString(),
  };
}

export function toDeviceGrant(
  grant: { approverPublicKey: string; wrap: string } | null | undefined,
): DeviceGrant | null {
  return grant
    ? { approverPublicKey: grant.approverPublicKey, wrap: grant.wrap }
    : null;
}

const OPEN = new Set(["pending", "responded", "revealed"]);

/** Stored status, or `expired` for an open request past `expiresAt`. */
export function pairingStatus(
  doc: Pick<IPairingRequest, "status" | "expiresAt">,
  now: Date = new Date(),
): PairingStatus {
  if (OPEN.has(doc.status) && doc.expiresAt.getTime() <= now.getTime()) {
    return "expired";
  }
  return doc.status;
}

export function toPairingRequest(
  doc: PairingDoc,
  deviceName: string,
): PairingDto {
  return {
    id: doc._id.toString(),
    deviceId: doc.deviceId.toString(),
    deviceName,
    devicePublicKey: doc.devicePublicKey,
    commitment: doc.commitment,
    approverDeviceId: doc.approverDeviceId?.toString() ?? null,
    approverPublicKey: doc.approverPublicKey ?? null,
    nonce: doc.nonce ?? null,
    grant: toDeviceGrant(doc.grant),
    status: pairingStatus(doc),
    expiresAt: doc.expiresAt.toISOString(),
  };
}
