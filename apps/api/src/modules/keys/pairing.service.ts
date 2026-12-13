import type {
  CreatePairingRequest,
  CreatePairingResponse,
  PairingRequest as PairingDto,
} from "@termio/common";
import { Types } from "mongoose";

import { assertPublicKeys, pairingCommitmentMatches } from "../../infra/e2e.js";
import { Events } from "../../infra/events.js";
import {
  HTTP400Error,
  HTTP403Error,
  HTTP404Error,
  HTTP409Error,
  HTTP410Error,
  HTTP429Error,
} from "../../infra/http-errors.js";
import { toObjectId, withTransaction } from "../../infra/mongoose.js";
import { Device } from "../../models/Device.model.js";
import {
  PairingRequest,
  type StoredPairingStatus,
} from "../../models/PairingRequest.model.js";
import {
  type PairingDoc,
  pairingStatus,
  toPairingRequest,
} from "./keys.mapper.js";
import { type Caller, requireBundle } from "./keys.service.js";

export const PAIRING_TTL_MS = 10 * 60 * 1000;
export const MAX_PAIRINGS_PER_HOUR = 5;
const HOUR_MS = 60 * 60 * 1000;
const OPEN: StoredPairingStatus[] = ["pending", "responded", "revealed"];

const pairingState = (message: string) =>
  new HTTP409Error(message, "PAIRING_STATE");
const pairingExpired = () =>
  new HTTP410Error("Pairing request expired", "PAIRING_EXPIRED");

async function toDto(doc: PairingDoc): Promise<PairingDto> {
  const device = await Device.findById(doc.deviceId, { name: 1 }).lean();
  return toPairingRequest(doc, device?.name ?? "Removed device");
}

/** SSE `pairing` with the full request to every stream of the account. */
async function publish(doc: PairingDoc): Promise<PairingDto> {
  const dto = await toDto(doc);
  Events.publish([doc.userId.toString()], "pairing", dto);
  return dto;
}

async function findRequest(
  userId: Types.ObjectId,
  id: string,
): Promise<PairingDoc> {
  const _id = toObjectId(id);
  const doc =
    _id &&
    (await PairingRequest.findOne({ _id, userId }).lean<PairingDoc | null>());
  if (!doc) throw new HTTP404Error("Pairing request not found");
  return doc;
}

/** Throws unless the request is in `status` and not expired. */
export function assertStatus(
  doc: Pick<PairingDoc, "status" | "expiresAt">,
  status: string,
): void {
  const current = pairingStatus(doc);
  if (current === "expired") throw pairingExpired();
  if (current !== status) {
    throw pairingState(`Pairing request is ${current}, expected ${status}`);
  }
}

/**
 * Applies `$set` only while the request is still in `from` and unexpired, so
 * concurrent calls cannot both advance it.
 */
async function transition(
  doc: PairingDoc,
  from: StoredPairingStatus,
  set: Record<string, unknown>,
): Promise<PairingDoc> {
  const updated = await PairingRequest.findOneAndUpdate(
    { _id: doc._id, status: from, expiresAt: { $gt: new Date() } },
    { $set: set },
    { returnDocument: "after" },
  ).lean<PairingDoc | null>();
  if (updated) return updated;
  assertStatus(await findRequest(doc.userId, doc._id.toString()), from);
  throw pairingState("Pairing request changed meanwhile");
}

/**
 * Step 1 (new device D). Max 5 per account per hour; D's older open
 * requests are denied.
 */
export async function create(
  caller: Caller,
  payload: CreatePairingRequest,
): Promise<CreatePairingResponse> {
  assertPublicKeys(payload.devicePublicKey);
  const userId = new Types.ObjectId(caller.id);
  await requireBundle(userId);
  const deviceId = new Types.ObjectId(caller.deviceId);
  // A device that holds keys never needs pairing; refusing it also stops a
  // password-only session that reused this device id from replacing them.
  const device = await Device.findOne(
    { _id: deviceId, userId },
    { grant: 1 },
  ).lean();
  if (!device) throw new HTTP404Error("Device not found");
  if (device.grant)
    throw pairingState("This device already has encryption keys");
  const lastHour = () =>
    PairingRequest.countDocuments({
      userId,
      createdAt: { $gt: new Date(Date.now() - HOUR_MS) },
    });
  const limited = () =>
    new HTTP429Error("Too many pairing requests; try again in an hour", 3600);
  if ((await lastHour()) >= MAX_PAIRINGS_PER_HOUR) throw limited();
  const created = await PairingRequest.create({
    userId,
    deviceId,
    devicePublicKey: payload.devicePublicKey,
    commitment: payload.commitment,
    expiresAt: new Date(Date.now() + PAIRING_TTL_MS),
  });
  // Re-count with this request in: concurrent creates cannot both slip in.
  if ((await lastHour()) > MAX_PAIRINGS_PER_HOUR) {
    await PairingRequest.deleteOne({ _id: created._id });
    throw limited();
  }
  const superseded = await PairingRequest.find(
    { userId, deviceId, status: { $in: OPEN }, _id: { $ne: created._id } },
    { _id: 1 },
  ).lean();
  if (superseded.length > 0) {
    await PairingRequest.updateMany(
      { _id: { $in: superseded.map((d) => d._id) }, status: { $in: OPEN } },
      { $set: { status: "denied" } },
    );
  }
  const doc = created.toObject() as PairingDoc;
  await publish(doc);
  return { id: doc._id.toString(), expiresAt: doc.expiresAt.toISOString() };
}

export async function listOpen(userId: string): Promise<PairingDto[]> {
  const docs = await PairingRequest.find({
    userId: new Types.ObjectId(userId),
    status: { $in: OPEN },
    expiresAt: { $gt: new Date() },
  })
    .sort({ createdAt: -1 })
    .lean<PairingDoc[]>();
  return Promise.all(docs.map(toDto));
}

export async function get(userId: string, id: string): Promise<PairingDto> {
  return toDto(await findRequest(new Types.ObjectId(userId), id));
}

/** Step 2 (approver A, a device holding a grant): attaches `E_pub`. */
export async function respond(
  caller: Caller,
  id: string,
  approverPublicKey: string,
): Promise<PairingDto> {
  assertPublicKeys(approverPublicKey);
  const userId = new Types.ObjectId(caller.id);
  const deviceId = new Types.ObjectId(caller.deviceId);
  const device = await Device.findOne(
    { _id: deviceId, userId },
    { grant: 1 },
  ).lean();
  if (!device?.grant) {
    throw new HTTP403Error("Only a device with encryption keys can approve");
  }
  const doc = await findRequest(userId, id);
  if (doc.deviceId.equals(deviceId)) {
    throw new HTTP403Error("A device cannot approve its own request");
  }
  assertStatus(doc, "pending");
  return publish(
    await transition(doc, "pending", {
      status: "responded",
      approverDeviceId: deviceId,
      approverPublicKey,
    }),
  );
}

/**
 * Step 3 (requester D): reveals `nD`. Single-shot (docs/E2E.md §5.3): a nonce
 * that does not open the commitment denies the request.
 */
export async function reveal(
  caller: Caller,
  id: string,
  nonce: string,
): Promise<PairingDto> {
  const userId = new Types.ObjectId(caller.id);
  const doc = await findRequest(userId, id);
  if (!doc.deviceId.equals(new Types.ObjectId(caller.deviceId))) {
    throw new HTTP403Error("Only the requesting device can reveal");
  }
  assertStatus(doc, "responded");
  if (!pairingCommitmentMatches(doc.devicePublicKey, nonce, doc.commitment)) {
    const denied = await PairingRequest.findOneAndUpdate(
      { _id: doc._id, status: "responded" },
      { $set: { status: "denied" } },
      { returnDocument: "after" },
    ).lean<PairingDoc | null>();
    if (denied) await publish(denied);
    throw new HTTP400Error(
      "Nonce does not match the commitment; start a new request",
      "COMMITMENT_MISMATCH",
    );
  }
  return publish(
    await transition(doc, "responded", { status: "revealed", nonce }),
  );
}

/**
 * Step 5 ✱ (the responding device, after the user compared the SAS): stores
 * the grant `{E_pub from respond, wrap}` and D's public key on D.
 */
export async function approve(
  caller: Caller,
  id: string,
  wrap: string,
): Promise<PairingDto> {
  const userId = new Types.ObjectId(caller.id);
  const doc = await findRequest(userId, id);
  if (!doc.approverDeviceId?.equals(new Types.ObjectId(caller.deviceId))) {
    throw new HTTP403Error("Only the responding device can approve");
  }
  assertStatus(doc, "revealed");
  const grant = { approverPublicKey: doc.approverPublicKey as string, wrap };
  const approved = await withTransaction(async (session) => {
    const updated = await PairingRequest.findOneAndUpdate(
      { _id: doc._id, status: "revealed", expiresAt: { $gt: new Date() } },
      { $set: { status: "approved", grant } },
      { returnDocument: "after", session },
    ).lean<PairingDoc | null>();
    if (!updated) return null;
    const device = await Device.updateOne(
      { _id: doc.deviceId, userId },
      { $set: { publicKey: doc.devicePublicKey, grant } },
      { session },
    );
    if (device.matchedCount === 0)
      throw pairingState("The requesting device was removed");
    return updated;
  });
  if (!approved) {
    assertStatus(await findRequest(userId, id), "revealed");
    throw pairingState("Pairing request changed meanwhile");
  }
  return publish(approved);
}

/** Either side cancels an open request; no grant is stored. */
export async function deny(userId: string, id: string): Promise<PairingDto> {
  const owner = new Types.ObjectId(userId);
  const doc = await findRequest(owner, id);
  const status = pairingStatus(doc);
  if (status === "expired") throw pairingExpired();
  if (!(OPEN as string[]).includes(status))
    throw pairingState(`Pairing request is already ${status}`);
  const updated = await PairingRequest.findOneAndUpdate(
    { _id: doc._id, status: { $in: OPEN } },
    { $set: { status: "denied" } },
    { returnDocument: "after" },
  ).lean<PairingDoc | null>();
  if (!updated) throw pairingState("Pairing request changed meanwhile");
  return publish(updated);
}

export * as PairingService from "./pairing.service.js";
