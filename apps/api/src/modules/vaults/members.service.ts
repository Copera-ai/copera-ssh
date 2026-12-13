import type { GrantMemberRequest, Member, MemberRole } from "@termio/common";
import { Types } from "mongoose";

import { assertPublicKeys } from "../../infra/e2e.js";
import { Events } from "../../infra/events.js";
import {
  HTTP400Error,
  HTTP403Error,
  HTTP404Error,
  HTTP409Error,
} from "../../infra/http-errors.js";
import {
  isDuplicateKeyError,
  toObjectId,
  withTransaction,
} from "../../infra/mongoose.js";
import { Invitation } from "../../models/Invitation.model.js";
import { Vault } from "../../models/Vault.model.js";
import { VaultMember } from "../../models/VaultMember.model.js";
import type { InvitationDoc } from "../invites/invites.mapper.js";
import { InvitesService } from "../invites/invites.service.js";
import { effectiveStatusFilter } from "../invites/invites.state.js";
import { loadProfiles } from "./profiles.js";
import { loadMembership, type MemberDoc } from "./vaults.access.js";
import { toMember } from "./vaults.mapper.js";
import { publishMembership } from "./vaults.service.js";

const memberNotFound = () => new HTTP404Error("Member not found");

async function present(
  docs: MemberDoc[],
  viewerId: string,
  viewerIsOwner: boolean,
): Promise<Member[]> {
  const viewer = new Types.ObjectId(viewerId);
  const profiles = await loadProfiles(docs.map((d) => d.userId));
  return docs.map((doc) =>
    toMember(doc, profiles.get(doc.userId.toString()), {
      userId: viewer,
      isOwner: viewerIsOwner,
    }),
  );
}

export async function list(userId: string, vaultId: string): Promise<Member[]> {
  const { vault, member } = await loadMembership(vaultId, userId, "read");
  const docs = await VaultMember.find({ vaultId: vault._id })
    .sort({ createdAt: 1 })
    .lean<MemberDoc[]>();
  return present(docs, userId, member.role === "owner");
}

async function one(
  vaultId: Types.ObjectId,
  target: Types.ObjectId,
  viewerId: string,
  viewerIsOwner: boolean,
) {
  const doc = await VaultMember.findOne({
    vaultId,
    userId: target,
  }).lean<MemberDoc>();
  if (!doc) throw memberNotFound();
  const [member] = await present([doc], viewerId, viewerIsOwner);
  return member!;
}

/** Owner changes a non-owner member's role. */
export async function updateRole(
  userId: string,
  vaultId: string,
  targetId: string,
  role: MemberRole,
): Promise<Member> {
  const { vault } = await loadMembership(vaultId, userId, "owner");
  const target = toObjectId(targetId);
  if (!target) throw memberNotFound();
  if (target.equals(vault.ownerId)) {
    throw new HTTP400Error("The owner's role cannot change");
  }
  const result = await VaultMember.updateOne(
    { vaultId: vault._id, userId: target },
    { $set: { role } },
  );
  if (result.matchedCount === 0) throw memberNotFound();
  await publishMembership(vault._id, "role-changed", target);
  return one(vault._id, target, userId, true);
}

/**
 * `DELETE /vaults/:id/members/:userId`: the owner removes a member, or a
 * member removes themself (`me`). The record goes away at once and the vault
 * is marked `rotationPending` until the owner's app rotates (docs/E2E.md §9.1).
 */
export async function remove(
  userId: string,
  vaultId: string,
  targetId: string,
): Promise<void> {
  const self = targetId === "me" || targetId === userId;
  const { vault, member } = await loadMembership(
    vaultId,
    userId,
    self ? "read" : "owner",
  );
  const target = self ? member.userId : toObjectId(targetId);
  if (!target) throw memberNotFound();
  if (target.equals(vault.ownerId)) {
    throw new HTTP400Error(
      self
        ? "The owner cannot leave; delete the vault instead"
        : "The owner cannot be removed",
    );
  }
  const removed = await withTransaction(async (session) => {
    const result = await VaultMember.deleteOne(
      { vaultId: vault._id, userId: target },
      { session },
    );
    if (result.deletedCount === 0) return false;
    await Vault.updateOne(
      { _id: vault._id },
      { $set: { rotationPending: true } },
      { session },
    );
    return true;
  }, vault._id.toString());
  if (!removed) throw memberNotFound();
  await publishMembership(
    vault._id,
    self ? "member-left" : "member-removed",
    target,
    [target.toString()],
  );
}

/**
 * ✱ Invitation step 6 (docs/E2E.md §7): the owner grants VK to the invitee
 * of a `revealed` invitation; the invitation completes and the member is
 * created, atomically.
 */
export async function grant(
  userId: string,
  vaultId: string,
  targetId: string,
  body: GrantMemberRequest,
): Promise<Member> {
  const { vault } = await loadMembership(vaultId, userId, "owner");
  const target = toObjectId(targetId);
  if (!target) throw memberNotFound();
  const { doc, actor } = await InvitesService.loadParty(userId, body.inviteId);
  if (!doc.vaultId.equals(vault._id) || !doc.inviteeId.equals(target)) {
    throw new HTTP404Error("Invitation not found");
  }
  InvitesService.check("grant", doc, actor);
  const { grant: g } = body;
  if (
    g.userId !== targetId ||
    g.granterId !== vault.ownerId.toString() ||
    g.keyVersion !== vault.keyVersion
  ) {
    throw new HTTP400Error(
      `Grant must be for ${targetId}, by the owner, at keyVersion ${vault.keyVersion}`,
      "INVALID_GRANT",
    );
  }
  assertPublicKeys(g.ephemeralPublicKey);

  let completed: InvitationDoc | null;
  try {
    completed = await withTransaction(async (session) => {
      // A write (not a read) on the vault, filtered on keyVersion: a
      // concurrent rotation then conflicts with this transaction instead of
      // leaving the new member with a grant at the old keyVersion.
      const current = await Vault.updateOne(
        { _id: vault._id, keyVersion: g.keyVersion },
        { $set: { updatedAt: new Date() } },
        { session },
      );
      if (current.matchedCount === 0) {
        const fresh = await Vault.findById(vault._id, { keyVersion: 1 })
          .session(session)
          .lean();
        throw new HTTP409Error(
          "The vault key changed; rebuild the grant",
          "KEY_VERSION_MISMATCH",
          { keyVersion: fresh?.keyVersion ?? vault.keyVersion },
        );
      }
      const invitation = await Invitation.findOneAndUpdate(
        {
          _id: doc._id,
          ...effectiveStatusFilter(["revealed"]),
          // The round whose code the owner's app compared, as read above.
          ...InvitesService.sameRound(doc),
        },
        { $set: { status: "completed" } },
        { returnDocument: "after", session },
      ).lean<InvitationDoc | null>();
      if (!invitation) return null;
      await VaultMember.create(
        [
          {
            vaultId: vault._id,
            userId: target,
            role: doc.role,
            grant: {
              userId: target,
              keyVersion: g.keyVersion,
              granterId: vault.ownerId,
              ephemeralPublicKey: g.ephemeralPublicKey,
              wrap: g.wrap,
            },
            memberPin: body.memberPin,
          },
        ],
        { session },
      );
      return invitation;
    }, vault._id.toString());
  } catch (error) {
    if (isDuplicateKeyError(error)) {
      throw new HTTP409Error(
        "This person is already a member",
        "ALREADY_MEMBER",
      );
    }
    throw error;
  }
  if (!completed)
    throw new HTTP409Error("Invitation changed meanwhile", "INVITE_STATE");
  Events.publish(
    [completed.inviterId.toString(), completed.inviteeId.toString()],
    "invite",
    {
      id: completed._id.toString(),
      vaultId: completed.vaultId.toString(),
      status: "completed",
    },
  );
  await publishMembership(vault._id, "member-added", target);
  return one(vault._id, target, userId, true);
}

/** ✱ Invitation step 7: the member stores its sealed copy of the owner's key. */
export async function putOwnerPin(
  userId: string,
  vaultId: string,
  ownerPin: string,
): Promise<Member> {
  const { vault, member } = await loadMembership(vaultId, userId, "read");
  if (member.role === "owner") {
    throw new HTTP403Error("The owner has no owner pin");
  }
  await VaultMember.updateOne({ _id: member._id }, { $set: { ownerPin } });
  await publishMembership(vault._id, "pin-updated", member.userId);
  return one(vault._id, member.userId, userId, false);
}

export * as MembersService from "./members.service.js";
