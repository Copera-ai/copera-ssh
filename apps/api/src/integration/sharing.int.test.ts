import { randomBytes } from "node:crypto";

import { afterAll, beforeAll, expect, it } from "vitest";

import {
  addMember,
  b64,
  type Client,
  inviteCommitment,
  makeClient,
  newUser,
  newVault,
  sealed,
} from "./client.js";
import { describeIntegration, type Harness, startApi } from "./harness.js";

const itemId = () => b64(randomBytes(16));

describeIntegration("vaults, invitations and items", () => {
  let h: Harness;
  let api: Client;

  beforeAll(async () => {
    h = await startApi();
    api = makeClient(h.baseUrl);
  });
  afterAll(async () => {
    await h?.close();
  });

  it("invitation guards: unknown email, existing member, decline, cancel, restart", async () => {
    const owner = await newUser(api);
    const invitee = await newUser(api);
    const vaultId = await newVault(api, owner);
    const missing = await api("POST", `/vaults/${vaultId}/invites`, {
      token: owner.token,
      body: { email: "nobody-here@example.test", role: "viewer" },
    });
    expect(missing).toMatchObject({
      status: 404,
      body: { code: "USER_NOT_FOUND" },
    });
    const invite = await api("POST", `/vaults/${vaultId}/invites`, {
      token: owner.token,
      body: { email: invitee.email, role: "viewer" },
    });
    expect(invite.status).toBe(201);
    const id = invite.body.id as string;
    const twice = await api("POST", `/vaults/${vaultId}/invites`, {
      token: owner.token,
      body: { email: invitee.email, role: "viewer" },
    });
    expect(twice).toMatchObject({
      status: 409,
      body: { code: "ALREADY_MEMBER" },
    });
    const lists = await api("GET", "/invites", { token: invitee.token });
    expect(lists.body.incoming.map((i: { id: string }) => i.id)).toContain(id);
    expect(
      (await api("GET", "/invites", { token: owner.token })).body.outgoing[0]
        .id,
    ).toBe(id);

    // Only the owner responds, only the invitee accepts.
    const nI = randomBytes(32);
    const commitment = inviteCommitment(
      id,
      vaultId,
      invitee.identityPublicKey,
      nI,
    );
    expect(
      (
        await api("POST", `/invites/${id}/accept`, {
          token: owner.token,
          body: { commitment },
        })
      ).status,
    ).toBe(403);
    expect(
      (
        await api("POST", `/invites/${id}/accept`, {
          token: invitee.token,
          body: { commitment },
        })
      ).body.status,
    ).toBe("accepted");
    const accepted = await api("GET", `/invites/${id}`, { token: owner.token });
    expect(accepted.body.inviteePublicKey).toBe(invitee.identityPublicKey);
    const again = await api("POST", `/invites/${id}/accept`, {
      token: invitee.token,
      body: { commitment },
    });
    expect(again).toMatchObject({
      status: 409,
      body: { code: "INVITE_STATE" },
    });
    const restarted = await api("POST", `/invites/${id}/restart`, {
      token: owner.token,
    });
    expect(restarted.body).toMatchObject({
      status: "pending",
      commitment: null,
      inviteePublicKey: null,
    });

    // Round expiry: a lapsed round reads pending and refuses respond.
    await api("POST", `/invites/${id}/accept`, {
      token: invitee.token,
      body: { commitment },
    });
    await h.db
      .collection("invitations")
      .updateOne(
        { _id: new (await import("mongoose")).Types.ObjectId(id) },
        { $set: { roundExpiresAt: new Date(Date.now() - 1000) } },
      );
    expect(
      (await api("GET", `/invites/${id}`, { token: owner.token })).body.status,
    ).toBe("pending");
    const late = await api("POST", `/invites/${id}/respond`, {
      token: owner.token,
      body: { nonce: b64(randomBytes(32)) },
    });
    expect(late).toMatchObject({ status: 409, body: { code: "INVITE_STATE" } });

    expect(
      (await api("POST", `/invites/${id}/decline`, { token: invitee.token }))
        .body.status,
    ).toBe("declined");
    expect(
      (await api("POST", `/invites/${id}/cancel`, { token: owner.token }))
        .status,
    ).toBe(409);

    // Invitation expiry → 410.
    const second = await api("POST", `/vaults/${vaultId}/invites`, {
      token: owner.token,
      body: { email: invitee.email, role: "viewer" },
    });
    const { Types } = await import("mongoose");
    await h.db
      .collection("invitations")
      .updateOne(
        { _id: new Types.ObjectId(second.body.id) },
        { $set: { expiresAt: new Date(Date.now() - 1000) } },
      );
    expect(
      (await api("GET", `/invites/${second.body.id}`, { token: invitee.token }))
        .body.status,
    ).toBe("expired");
    const expired = await api("POST", `/invites/${second.body.id}/accept`, {
      token: invitee.token,
      body: { commitment },
    });
    expect(expired).toMatchObject({
      status: 410,
      body: { code: "INVITE_EXPIRED" },
    });
    const third = await api("POST", `/vaults/${vaultId}/invites`, {
      token: owner.token,
      body: { email: invitee.email, role: "viewer" },
    });
    expect(
      (
        await api("POST", `/invites/${third.body.id}/cancel`, {
          token: owner.token,
        })
      ).body.status,
    ).toBe("cancelled");
  });

  it("members: visibility, leave sets rotationPending, owner rules", async () => {
    const owner = await newUser(api);
    const member = await newUser(api);
    const vaultId = await newVault(api, owner);
    await addMember(api, owner, member, vaultId, "editor");
    const asOwner = await api("GET", `/vaults/${vaultId}/members`, {
      token: owner.token,
    });
    const memberSeenByOwner = asOwner.body.find(
      (m: { userId: string }) => m.userId === member.id,
    );
    expect(memberSeenByOwner.memberPin).not.toBeNull();
    expect(memberSeenByOwner.grant).toBeNull();
    const asMember = await api("GET", `/vaults/${vaultId}/members`, {
      token: member.token,
    });
    expect(
      asMember.body.every((m: { memberPin: unknown }) => m.memberPin === null),
    ).toBe(true);
    const vaults = await api("GET", "/vaults", { token: member.token });
    expect(vaults.body[0]).toMatchObject({
      id: vaultId,
      memberCount: 2,
      me: { role: "editor" },
    });
    expect(vaults.body[0].me.grant.userId).toBe(member.id);

    expect(
      (
        await api("DELETE", `/vaults/${vaultId}/members/me`, {
          token: owner.token,
        })
      ).status,
    ).toBe(400);
    expect(
      (
        await api("DELETE", `/vaults/${vaultId}/members/${owner.id}`, {
          token: member.token,
        })
      ).status,
    ).toBe(403);
    expect(
      (
        await api("DELETE", `/vaults/${vaultId}/members/me`, {
          token: member.token,
        })
      ).status,
    ).toBe(204);
    const after = await api("GET", `/vaults/${vaultId}`, {
      token: owner.token,
    });
    expect(after.body).toMatchObject({ rotationPending: true, memberCount: 1 });
    const rotated = await api("POST", `/vaults/${vaultId}/rotate`, {
      token: owner.token,
      proof: owner.proof,
      body: {
        fromKeyVersion: 1,
        keyVersion: 2,
        grants: [
          {
            userId: owner.id,
            keyVersion: 2,
            granterId: owner.id,
            ephemeralPublicKey: owner.identityPublicKey,
            wrap: sealed(61),
          },
        ],
        items: [],
      },
    });
    expect(rotated.body).toEqual({ keyVersion: 2, changeSeq: 1 });
    expect(
      (await api("GET", `/vaults/${vaultId}`, { token: owner.token })).body
        .rotationPending,
    ).toBe(false);
  });

  it("items: create, update, tombstone revive, re-delete no-op, validation", async () => {
    const owner = await newUser(api);
    const vaultId = await newVault(api, owner, "personal");
    const id = itemId();
    const put = (baseRev: number, blob = sealed(93)) =>
      api("PUT", `/vaults/${vaultId}/items/${id}`, {
        token: owner.token,
        body: { baseRev, keyVersion: 1, blob },
      });
    expect((await put(0)).body).toMatchObject({
      rev: 1,
      seq: 1,
      deleted: false,
    });
    expect((await put(0)).body).toMatchObject({
      code: "VERSION_CONFLICT",
      rev: 1,
    });
    expect((await put(1, sealed(94))).body.code).toBe("VALIDATION_ERROR");
    const del = await api("DELETE", `/vaults/${vaultId}/items/${id}`, {
      token: owner.token,
      body: { baseRev: 1 },
    });
    expect(del.body).toMatchObject({
      rev: 2,
      seq: 2,
      deleted: true,
      blob: null,
    });
    const again = await api("DELETE", `/vaults/${vaultId}/items/${id}`, {
      token: owner.token,
      body: { baseRev: 2 },
    });
    expect(again.body).toMatchObject({ rev: 2, seq: 2 });
    expect((await put(2)).body).toMatchObject({
      rev: 3,
      seq: 3,
      deleted: false,
    });
    const changes = await api("GET", `/vaults/${vaultId}/changes?cursor=2`, {
      token: owner.token,
    });
    expect(changes.body).toMatchObject({ cursor: 3, hasMore: false });
    expect(changes.body.items).toHaveLength(1);
    const batchConflict = await api("POST", `/vaults/${vaultId}/items/batch`, {
      token: owner.token,
      body: {
        keyVersion: 1,
        ops: [{ id, baseRev: 1, blob: sealed(93), deleted: false }],
      },
    });
    expect(batchConflict.body).toMatchObject({
      code: "VERSION_CONFLICT",
      conflicts: [{ id, rev: 3 }],
    });
    const stranger = await newUser(api);
    expect(
      (
        await api("GET", `/vaults/${vaultId}/changes`, {
          token: stranger.token,
        })
      ).status,
    ).toBe(404);
    const badId = await api("PUT", `/vaults/${vaultId}/items/short`, {
      token: owner.token,
      body: { baseRev: 0, keyVersion: 1, blob: sealed(93) },
    });
    expect(badId.status).toBe(400);
  });

  it("DELETE vault removes members, items and invitations", async () => {
    const owner = await newUser(api);
    const member = await newUser(api);
    const vaultId = await newVault(api, owner);
    await addMember(api, owner, member, vaultId);
    await api("PUT", `/vaults/${vaultId}/items/${itemId()}`, {
      token: member.token,
      body: { baseRev: 0, keyVersion: 1, blob: sealed(93) },
    });
    expect(
      (await api("DELETE", `/vaults/${vaultId}`, { token: owner.token }))
        .status,
    ).toBe(403);
    expect(
      (
        await api("DELETE", `/vaults/${vaultId}`, {
          token: owner.token,
          proof: owner.proof,
        })
      ).status,
    ).toBe(204);
    const { Types } = await import("mongoose");
    const vid = new Types.ObjectId(vaultId);
    for (const name of ["vault_members", "items", "invitations"]) {
      expect(await h.db.collection(name).countDocuments({ vaultId: vid })).toBe(
        0,
      );
    }
    expect((await api("GET", "/vaults", { token: member.token })).body).toEqual(
      [],
    );
  });
});
