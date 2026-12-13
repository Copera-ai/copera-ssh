import type { Device as DeviceDto } from "@termio/common";
import { Types } from "mongoose";

import { HTTP404Error } from "../../infra/http-errors.js";
import { toObjectId } from "../../infra/mongoose.js";
import { Device } from "../../models/Device.model.js";
import { PairingRequest } from "../../models/PairingRequest.model.js";
import { Session } from "../../models/Session.model.js";
import { revokeSessions } from "../auth/sessions.js";
import { toDevice } from "./devices.mapper.js";

/**
 * Devices with at least one live session, plus signed-out ones that still
 * hold a grant (so they can be revoked). Most recently seen first.
 */
export async function list(
  userId: string,
  currentDeviceId: string,
): Promise<DeviceDto[]> {
  const owner = new Types.ObjectId(userId);
  const sessions = await Session.find(
    { userId: owner, revokedAt: null, expiresAt: { $gt: new Date() } },
    { deviceId: 1 },
  ).lean();
  const signedIn = new Set(sessions.map((s) => s.deviceId.toString()));
  const devices = await Device.find({
    userId: owner,
    $or: [
      { _id: { $in: sessions.map((s) => s.deviceId) } },
      { grant: { $ne: null } },
    ],
  })
    .sort({ lastSeenAt: -1 })
    .lean();
  return devices.map((d) =>
    toDevice(d, {
      current: d._id.toString() === currentDeviceId,
      signedIn: signedIn.has(d._id.toString()),
    }),
  );
}

/**
 * Deletes the device with its grant, revokes its sessions and denies its open
 * pairing requests (docs/E2E.md §5.6: MK is not rotated; a copy the device
 * kept stays usable).
 */
export async function removeDevice(userId: string, id: string): Promise<void> {
  const owner = new Types.ObjectId(userId);
  const deviceId = toObjectId(id);
  const device =
    deviceId &&
    (await Device.findOne({ _id: deviceId, userId: owner }, { _id: 1 }).lean());
  if (!device) throw new HTTP404Error("Device not found");
  await revokeSessions({ deviceId: device._id });
  await Device.deleteOne({ _id: device._id });
  await PairingRequest.updateMany(
    {
      userId: owner,
      $or: [{ deviceId: device._id }, { approverDeviceId: device._id }],
      status: { $in: ["pending", "responded", "revealed"] },
    },
    { $set: { status: "denied" } },
  );
}

/** Revokes every session of the account except the caller's. */
export async function signOutOthers(
  userId: string,
  sessionId: string,
): Promise<number> {
  return revokeSessions({
    userId: new Types.ObjectId(userId),
    _id: { $ne: new Types.ObjectId(sessionId) },
  });
}

export * as DevicesService from "./devices.service.js";
