import type { Types } from "mongoose";

import { Events } from "../../infra/events.js";
import { RefreshToken } from "../../models/RefreshToken.model.js";
import { Session } from "../../models/Session.model.js";

/** Revokes matching live sessions (families) and every token in them. */
export async function revokeSessions(filter: {
  _id?: Types.ObjectId | { $ne: Types.ObjectId };
  userId?: Types.ObjectId;
  deviceId?: Types.ObjectId;
}): Promise<number> {
  const sessions = await Session.find(
    { ...filter, revokedAt: null },
    { _id: 1 },
  ).lean();
  if (sessions.length === 0) return 0;
  const ids = sessions.map((s) => s._id);
  const now = new Date();
  await Session.updateMany({ _id: { $in: ids } }, { $set: { revokedAt: now } });
  await RefreshToken.updateMany(
    { sessionId: { $in: ids }, revokedAt: null },
    { $set: { revokedAt: now } },
  );
  // Open SSE streams of these sessions end now, not at their next request.
  Events.revokeSessions(ids.map((id) => id.toString()));
  return ids.length;
}
