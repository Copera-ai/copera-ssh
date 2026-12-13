import type { Device } from "@termio/common";

import type { IDevice } from "../../models/Device.model.js";

type DeviceDoc = IDevice & { _id: { toString(): string }; createdAt?: Date };

export function toDevice(
  doc: DeviceDoc,
  flags: { current: boolean; signedIn: boolean },
): Device {
  return {
    id: doc._id.toString(),
    name: doc.name,
    platform: doc.platform,
    appVersion: doc.appVersion ?? null,
    lastSeenAt: doc.lastSeenAt.toISOString(),
    createdAt: (doc.createdAt ?? doc.lastSeenAt).toISOString(),
    current: flags.current,
    hasGrant: !!doc.grant,
    signedIn: flags.signedIn,
  };
}
