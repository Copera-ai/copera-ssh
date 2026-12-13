import type {
  CreateInvitationRequest,
  Invitation as InvitationDto,
  InvitationList,
} from "@termio/common";
import { type ClientSession, Types } from "mongoose";

import { inviteCommitmentMatches } from "../../infra/e2e.js";
import { Events } from "../../infra/events.js";
import {
  HTTP400Error,
  HTTP403Error,
  HTTP404Error,
  HTTP409Error,
  HTTP429Error,
} from "../../infra/http-errors.js";
import { toObjectId } from "../../infra/mongoose.js";
import { Invitation } from "../../models/Invitation.model.js";
import { User } from "../../models/User.model.js";
import { Vault } from "../../models/Vault.model.js";
import { VaultMember } from "../../models/VaultMember.model.js";
import { requireBundle } from "../keys/keys.service.js";
import { loadMembership } from "../vaults/vaults.access.js";
import { type InvitationDoc, toInvitation } from "./invites.mapper.js";
import {
  ACTION_RULES,
  assertTransition,
  effectiveStatus,
  effectiveStatusFilter,
  INVITE_TTL_MS,
  type InviteAction,
  type InviteActor,
  MAX_INVITES_PER_VAULT_PER_DAY,
  OPEN_STATES,
  RESET_ROUND,
  ROUND_TTL_MS,
} from "./invites.state.js";

const DAY_MS = 24 * 60 * 60 * 1000;
const notFound = () => new HTTP404Error("Invitation not found");

async function present(docs: InvitationDoc[]): Promise<InvitationDto[]> {
  const [vaults, inviters] = await Promise.all([
    Vault.find(
      { _id: { $in: docs.map((d) => d.vaultId) } },
      { name: 1 },
    ).lean(),
    User.find(
      { _id: { $in: docs.map((d) => d.inviterId) } },
      { email: 1 },
    ).lean(),
  ]);
  const names = new Map(vaults.map((v) => [v._id.toString(), v.name]));
  const emails = new Map(inviters.map((u) => [u._id.toString(), u.email]));
  const now = new Date();
  return docs.map((doc) =>
    toInvitation(
      doc,
      {
        vaultName: names.get(doc.vaultId.toString()) ?? "",
        inviterEmail: emails.get(doc.inviterId.toString()) ?? "",
      },
      now,
    ),
  );
}

/** SSE `invite` to both parties, after the change committed. */
async function publish(doc: InvitationDoc): Promise<InvitationDto> {
  const [dto] = await present([doc]);
  Events.publish(
    [doc.inviterId.toString(), doc.inviteeId.toString()],
    "invite",
    {
      id: dto!.id,
      vaultId: dto!.vaultId,
      status: dto!.status,
    },
  );
  return dto!;
}

/** Owner of a shared vault invites an existing account by email. */
export async function create(
  userId: string,
  vaultId: string,
  body: CreateInvitationRequest,
): Promise<InvitationDto> {
  const { vault } = await loadMembership(vaultId, userId, "owner");
  if (vault.kind === "personal") {
    throw new HTTP400Error(
      "A personal vault cannot be shared",
      "PERSONAL_VAULT",
    );
  }
  const ownerBundle = await requireBundle(userId);
  const invitee = await User.findOne({ email: body.email }, { _id: 1 }).lean();
  if (!invitee)
    throw new HTTP404Error("No account uses this email", "USER_NOT_FOUND");
  if (await VaultMember.exists({ vaultId: vault._id, userId: invitee._id })) {
    throw new HTTP409Error("This person is already a member", "ALREADY_MEMBER");
  }
  const now = new Date();
  if (
    await Invitation.exists({
      vaultId: vault._id,
      inviteeId: invitee._id,
      status: { $in: [...OPEN_STATES] },
      expiresAt: { $gt: now },
    })
  ) {
    throw new HTTP409Error(
      "This person already has an open invitation",
      "ALREADY_MEMBER",
    );
  }
  const today = await Invitation.countDocuments({
    vaultId: vault._id,
    createdAt: { $gt: new Date(now.getTime() - DAY_MS) },
  });
  if (today >= MAX_INVITES_PER_VAULT_PER_DAY) {
    throw new HTTP429Error("Too many invitations for this vault today", 3600);
  }
  const doc = await Invitation.create({
    vaultId: vault._id,
    inviterId: new Types.ObjectId(userId),
    inviteeEmail: body.email,
    inviteeId: invitee._id,
    role: body.role,
    ownerPublicKey: ownerBundle.identityPublicKey,
    expiresAt: new Date(now.getTime() + INVITE_TTL_MS),
  });
  return publish(doc.toObject() as InvitationDoc);
}

export async function list(userId: string): Promise<InvitationList> {
  const me = new Types.ObjectId(userId);
  const [incoming, outgoing] = await Promise.all([
    Invitation.find({ inviteeId: me })
      .sort({ createdAt: -1 })
      .lean<InvitationDoc[]>(),
    Invitation.find({ inviterId: me })
      .sort({ createdAt: -1 })
      .lean<InvitationDoc[]>(),
  ]);
  return {
    incoming: await present(incoming),
    outgoing: await present(outgoing),
  };
}

/** The invitation and the caller's side of it; 404 for non-parties. */
export async function loadParty(
  userId: string,
  id: string,
  session?: ClientSession,
): Promise<{ doc: InvitationDoc; actor: InviteActor }> {
  const _id = toObjectId(id);
  const doc =
    _id &&
    (await Invitation.findById(_id)
      .session(session ?? null)
      .lean<InvitationDoc>());
  if (!doc) throw notFound();
  if (doc.inviterId.toString() === userId) return { doc, actor: "owner" };
  if (doc.inviteeId.toString() === userId) return { doc, actor: "invitee" };
  throw notFound();
}

export async function get(userId: string, id: string): Promise<InvitationDto> {
  const { doc } = await loadParty(userId, id);
  const [dto] = await present([doc]);
  return dto!;
}

/** Checks actor and state for `action`; returns the effective status. */
export function check(
  action: InviteAction,
  doc: InvitationDoc,
  actor: InviteActor,
  now = new Date(),
) {
  if (!ACTION_RULES[action].actors.includes(actor)) {
    throw new HTTP403Error(
      `Only the ${ACTION_RULES[action].actors.join(" or ")} can ${action}`,
    );
  }
  const current = effectiveStatus(doc, now);
  assertTransition(action, current);
  return current;
}

/**
 * The round fields as read: a conditional update with them only applies to
 * the same round (not one restarted and re-accepted in between).
 */
export function sameRound(doc: InvitationDoc): Record<string, unknown> {
  return {
    commitment: doc.commitment ?? null,
    ownerNonce: doc.ownerNonce ?? null,
    inviteeNonce: doc.inviteeNonce ?? null,
  };
}

/** Applies `set` only if the effective status is still one `action` allows. */
async function transition(
  action: InviteAction,
  doc: InvitationDoc,
  set: Record<string, unknown>,
  round: Record<string, unknown> = {},
): Promise<InvitationDoc> {
  const now = new Date();
  const updated = await Invitation.findOneAndUpdate(
    {
      _id: doc._id,
      ...effectiveStatusFilter(ACTION_RULES[action].from, now),
      ...round,
    },
    { $set: set },
    { returnDocument: "after" },
  ).lean<InvitationDoc | null>();
  if (updated) return updated;
  const fresh = await Invitation.findById(doc._id).lean<InvitationDoc>();
  if (!fresh) throw notFound();
  assertTransition(action, effectiveStatus(fresh));
  throw new HTTP409Error("Invitation changed meanwhile", "INVITE_STATE");
}

async function step(
  action: InviteAction,
  userId: string,
  id: string,
  set: (
    doc: InvitationDoc,
  ) => Promise<Record<string, unknown>> | Record<string, unknown>,
  bindRound = false,
): Promise<InvitationDto> {
  const { doc, actor } = await loadParty(userId, id);
  check(action, doc, actor);
  const round = bindRound ? sameRound(doc) : {};
  return publish(await transition(action, doc, await set(doc), round));
}

/** Step 2 (invitee): commitment; the server attaches the invitee's identity key. */
export function accept(userId: string, id: string, commitment: string) {
  return step("accept", userId, id, async () => {
    const bundle = await requireBundle(userId);
    return {
      ...RESET_ROUND,
      status: "accepted",
      commitment,
      inviteePublicKey: bundle.identityPublicKey,
      roundExpiresAt: new Date(Date.now() + ROUND_TTL_MS),
    };
  });
}

/** Step 3 (owner): `nO`. */
export function respond(userId: string, id: string, nonce: string) {
  return step(
    "respond",
    userId,
    id,
    () => ({ status: "responded", ownerNonce: nonce }),
    true,
  );
}

/**
 * Step 4 (invitee): `nI` must open the commitment. A mismatch resets the
 * round to `pending` (single shot) and answers 400 COMMITMENT_MISMATCH.
 */
export async function reveal(
  userId: string,
  id: string,
  nonce: string,
): Promise<InvitationDto> {
  const { doc, actor } = await loadParty(userId, id);
  check("reveal", doc, actor);
  const opens = inviteCommitmentMatches({
    inviteId: doc._id.toString(),
    vaultId: doc.vaultId.toString(),
    inviteePublicKey: doc.inviteePublicKey as string,
    nonce,
    commitment: doc.commitment as string,
  });
  if (!opens) {
    const reset = await Invitation.findOneAndUpdate(
      { _id: doc._id, ...effectiveStatusFilter(["responded"]) },
      { $set: RESET_ROUND },
      { returnDocument: "after" },
    ).lean<InvitationDoc | null>();
    if (reset) await publish(reset);
    throw new HTTP400Error(
      "Nonce does not match the commitment; the invitation was reset",
      "COMMITMENT_MISMATCH",
    );
  }
  return publish(
    await transition(
      "reveal",
      doc,
      { status: "revealed", inviteeNonce: nonce },
      sameRound(doc),
    ),
  );
}

export function restart(userId: string, id: string) {
  return step("restart", userId, id, () => ({ ...RESET_ROUND }));
}

export function decline(userId: string, id: string) {
  return step("decline", userId, id, () => ({ status: "declined" }));
}

export function cancel(userId: string, id: string) {
  return step("cancel", userId, id, () => ({ status: "cancelled" }));
}

export * as InvitesService from "./invites.service.js";
