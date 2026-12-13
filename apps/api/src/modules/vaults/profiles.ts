import type { Types } from "mongoose";

import { KeyBundle } from "../../models/KeyBundle.model.js";
import { User } from "../../models/User.model.js";
import type { MemberProfile } from "./vaults.mapper.js";

/** Email, name and published identity key per user id. */
export async function loadProfiles(
  userIds: Types.ObjectId[],
): Promise<Map<string, MemberProfile>> {
  const [users, bundles] = await Promise.all([
    User.find({ _id: { $in: userIds } }, { email: 1, name: 1 }).lean(),
    KeyBundle.find(
      { userId: { $in: userIds } },
      { userId: 1, identityPublicKey: 1 },
    ).lean(),
  ]);
  const keys = new Map(
    bundles.map((b) => [b.userId.toString(), b.identityPublicKey]),
  );
  return new Map(
    users.map((u) => [
      u._id.toString(),
      {
        email: u.email,
        name: u.name,
        identityPublicKey: keys.get(u._id.toString()) ?? null,
      },
    ]),
  );
}
