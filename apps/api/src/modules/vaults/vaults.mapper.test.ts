import { Types } from "mongoose";
import { describe, expect, it } from "vitest";

import type { MemberDoc } from "./vaults.access.js";
import { toMember } from "./vaults.mapper.js";

const owner = new Types.ObjectId();
const member = new Types.ObjectId();
const vaultId = new Types.ObjectId();

const grant = {
  userId: member,
  keyVersion: 1,
  granterId: owner,
  ephemeralPublicKey: "E",
  wrap: "W",
};
const doc: MemberDoc = {
  _id: new Types.ObjectId(),
  vaultId,
  userId: member,
  role: "editor",
  grant,
  ownerPin: "OPIN",
  memberPin: "MPIN",
};
const profile = { email: "m@example.test", name: "M", identityPublicKey: "IK" };

describe("toMember visibility", () => {
  it("shows the grant and ownerPin only to the member itself", () => {
    const self = toMember(doc, profile, { userId: member, isOwner: false });
    expect(self.grant?.wrap).toBe("W");
    expect(self.ownerPin).toBe("OPIN");
    expect(self.memberPin).toBeNull();
  });

  it("shows memberPin only to the owner, never the member's grant", () => {
    const seenByOwner = toMember(doc, profile, {
      userId: owner,
      isOwner: true,
    });
    expect(seenByOwner.memberPin).toBe("MPIN");
    expect(seenByOwner.grant).toBeNull();
    expect(seenByOwner.ownerPin).toBeNull();
  });

  it("hides every key field from other members", () => {
    const other = toMember(doc, profile, {
      userId: new Types.ObjectId(),
      isOwner: false,
    });
    expect(other.grant).toBeNull();
    expect(other.ownerPin).toBeNull();
    expect(other.memberPin).toBeNull();
    expect(other.identityPublicKey).toBe("IK");
  });
});
