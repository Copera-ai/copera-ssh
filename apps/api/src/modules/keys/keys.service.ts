import type {
  DeviceKeys,
  KeyBundle as KeyBundleDto,
  PutDeviceKeysRequest,
  PutKeyBundleRequest,
  UserIdentity,
} from "@termio/common";
import { Types } from "mongoose";

import { invalidKeyProof } from "../../hooks/key-proof.hook.js";
import { assertPublicKeys, proofMatches } from "../../infra/e2e.js";
import { HTTP404Error, HTTP409Error } from "../../infra/http-errors.js";
import {
  isDuplicateKeyError,
  toObjectId,
  withTransaction,
} from "../../infra/mongoose.js";
import { Device } from "../../models/Device.model.js";
import { Invitation } from "../../models/Invitation.model.js";
import { KeyBundle } from "../../models/KeyBundle.model.js";
import { VaultMember } from "../../models/VaultMember.model.js";
import { toDeviceGrant, toKeyBundle } from "./keys.mapper.js";

export interface Caller {
  id: string;
  deviceId: string;
}

export const keysNotSetUp = (message = "Set up encryption keys first") =>
  new HTTP409Error(message, "KEYS_NOT_SET_UP");

export async function findBundle(userId: string | Types.ObjectId) {
  return KeyBundle.findOne({ userId }).lean();
}

export async function requireBundle(userId: string | Types.ObjectId) {
  const bundle = await findBundle(userId);
  if (!bundle) throw keysNotSetUp();
  return bundle;
}

export async function getBundle(userId: string): Promise<KeyBundleDto> {
  const bundle = await findBundle(userId);
  if (!bundle) throw new HTTP404Error("No key bundle yet");
  return toKeyBundle(bundle);
}

/**
 * First key setup (docs/E2E.md §4.3 step 5). No hash is stored yet, so the
 * proof is checked against `ownerProofHash` from the body; the bundle and the
 * calling device's own grant are stored in one transaction.
 */
export async function putBundle(
  caller: Caller,
  proof: string | undefined,
  body: PutKeyBundleRequest,
): Promise<KeyBundleDto> {
  assertPublicKeys(
    body.identityPublicKey,
    body.devicePublicKey,
    body.deviceGrant.approverPublicKey,
  );
  if (!proofMatches(proof, body.ownerProofHash)) throw invalidKeyProof();
  const userId = new Types.ObjectId(caller.id);
  const keysExist = () =>
    new HTTP409Error("Encryption keys are already set up", "KEYS_EXIST");
  if (await KeyBundle.exists({ userId })) throw keysExist();
  try {
    const created = await withTransaction(async (session) => {
      const [bundle] = await KeyBundle.create(
        [
          {
            userId,
            identityPublicKey: body.identityPublicKey,
            identityPrivateWrap: body.identityPrivateWrap,
            recoveryWrap: body.recoveryWrap,
            ownerProofHash: body.ownerProofHash,
          },
        ],
        { session },
      );
      const device = await Device.updateOne(
        { _id: new Types.ObjectId(caller.deviceId), userId },
        { $set: { publicKey: body.devicePublicKey, grant: body.deviceGrant } },
        { session },
      );
      if (device.matchedCount === 0) throw new HTTP404Error("Device not found");
      return bundle!.toObject();
    });
    return toKeyBundle(created);
  } catch (error) {
    if (isDuplicateKeyError(error)) throw keysExist();
    throw error;
  }
}

export async function getDevice(caller: Caller): Promise<DeviceKeys> {
  const device = await Device.findOne(
    {
      _id: new Types.ObjectId(caller.deviceId),
      userId: new Types.ObjectId(caller.id),
    },
    { publicKey: 1, grant: 1 },
  ).lean();
  if (!device) throw new HTTP404Error("Device not found");
  return {
    deviceId: device._id.toString(),
    publicKey: device.publicKey ?? null,
    grant: toDeviceGrant(device.grant),
  };
}

/** ✱ Self-grant after the recovery-key path (docs/E2E.md §5.4). */
export async function putDevice(
  caller: Caller,
  body: PutDeviceKeysRequest,
): Promise<DeviceKeys> {
  assertPublicKeys(body.publicKey, body.grant.approverPublicKey);
  await requireBundle(caller.id);
  const device = await Device.findOneAndUpdate(
    {
      _id: new Types.ObjectId(caller.deviceId),
      userId: new Types.ObjectId(caller.id),
    },
    { $set: { publicKey: body.publicKey, grant: body.grant } },
    { returnDocument: "after", projection: { publicKey: 1, grant: 1 } },
  ).lean();
  if (!device) throw new HTTP404Error("Device not found");
  return {
    deviceId: device._id.toString(),
    publicKey: device.publicKey ?? null,
    grant: toDeviceGrant(device.grant),
  };
}

/** ✱ Replaces the recovery wrap; the old recovery key stops working. */
export async function putRecovery(
  userId: string,
  recoveryWrap: string,
): Promise<void> {
  const result = await KeyBundle.updateOne(
    { userId },
    { $set: { recoveryWrap } },
  );
  if (result.matchedCount === 0) throw keysNotSetUp();
}

/** Whether `a` may see `b`'s identity key: self, co-member or invitation counterpart. */
export async function canSeeIdentity(
  a: Types.ObjectId,
  b: Types.ObjectId,
): Promise<boolean> {
  if (a.equals(b)) return true;
  const vaultIds = await VaultMember.find({ userId: a }, { vaultId: 1 }).lean();
  if (
    vaultIds.length > 0 &&
    (await VaultMember.exists({
      userId: b,
      vaultId: { $in: vaultIds.map((m) => m.vaultId) },
    }))
  ) {
    return true;
  }
  return !!(await Invitation.exists({
    status: { $nin: ["cancelled", "declined"] },
    $or: [
      { inviterId: a, inviteeId: b },
      { inviterId: b, inviteeId: a },
    ],
  }));
}

export async function getIdentity(
  callerId: string,
  userId: string,
): Promise<UserIdentity> {
  const target = toObjectId(userId);
  const notFound = () => new HTTP404Error("Identity not found");
  if (
    !target ||
    !(await canSeeIdentity(new Types.ObjectId(callerId), target))
  ) {
    throw notFound();
  }
  const bundle = await findBundle(target);
  if (!bundle) throw notFound();
  return {
    userId: target.toString(),
    identityPublicKey: bundle.identityPublicKey,
  };
}

export * as KeysService from "./keys.service.js";
