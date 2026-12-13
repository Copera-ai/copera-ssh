import type { InvitationStatus } from "@termio/common";

import { HTTP409Error, HTTP410Error } from "../../infra/http-errors.js";
import type { StoredInvitationStatus } from "../../models/Invitation.model.js";

/**
 * Invitation state machine (docs/E2E.md §7, §7.2). Pure: no DB. A round
 * (`accepted` → `responded` → `revealed`) lasts 30 min and then reads, and
 * behaves, as `pending` with its commitment and nonces cleared; an open
 * invitation past its 7-day `expiresAt` reads `expired`.
 */
export const ROUND_TTL_MS = 30 * 60 * 1000;
export const INVITE_TTL_MS = 7 * 24 * 60 * 60 * 1000;
export const MAX_INVITES_PER_VAULT_PER_DAY = 20;

export const ROUND_STATES = ["accepted", "responded", "revealed"] as const;
export const OPEN_STATES = ["pending", ...ROUND_STATES] as const;
const TERMINAL = new Set<StoredInvitationStatus>([
  "completed",
  "declined",
  "cancelled",
]);
const IN_ROUND = new Set<string>(ROUND_STATES);

export interface InviteTimes {
  status: StoredInvitationStatus;
  expiresAt: Date;
  roundExpiresAt?: Date | null;
}

export function effectiveStatus(
  doc: InviteTimes,
  now: Date = new Date(),
): InvitationStatus {
  if (TERMINAL.has(doc.status)) return doc.status;
  if (doc.expiresAt.getTime() <= now.getTime()) return "expired";
  if (
    IN_ROUND.has(doc.status) &&
    (!doc.roundExpiresAt || doc.roundExpiresAt.getTime() <= now.getTime())
  ) {
    return "pending";
  }
  return doc.status;
}

/** Fields that return an invitation to a fresh `pending` (restart, round expiry). */
export const RESET_ROUND = {
  status: "pending",
  inviteePublicKey: null,
  commitment: null,
  ownerNonce: null,
  inviteeNonce: null,
  roundExpiresAt: null,
} as const;

/** The document as clients should see it: a lapsed round shows as reset. */
export function normalized<T extends InviteTimes>(
  doc: T,
  now: Date = new Date(),
): T {
  if (IN_ROUND.has(doc.status) && effectiveStatus(doc, now) === "pending") {
    return { ...doc, ...RESET_ROUND };
  }
  return doc;
}

export type InviteAction =
  | "accept"
  | "respond"
  | "reveal"
  | "grant"
  | "restart"
  | "decline"
  | "cancel";

export type InviteActor = "owner" | "invitee";

export const ACTION_RULES: Record<
  InviteAction,
  { actors: InviteActor[]; from: InvitationStatus[] }
> = {
  accept: { actors: ["invitee"], from: ["pending"] },
  respond: { actors: ["owner"], from: ["accepted"] },
  reveal: { actors: ["invitee"], from: ["responded"] },
  grant: { actors: ["owner"], from: ["revealed"] },
  restart: { actors: ["owner", "invitee"], from: [...OPEN_STATES] },
  decline: { actors: ["invitee"], from: [...OPEN_STATES] },
  cancel: { actors: ["owner"], from: [...OPEN_STATES] },
};

/** Throws 410 INVITE_EXPIRED / 409 INVITE_STATE unless `action` is allowed now. */
export function assertTransition(
  action: InviteAction,
  current: InvitationStatus,
): void {
  if (current === "expired") {
    throw new HTTP410Error("Invitation expired", "INVITE_EXPIRED");
  }
  const { from } = ACTION_RULES[action];
  if (!from.includes(current)) {
    throw new HTTP409Error(
      `Invitation is ${current}; ${action} needs ${from.join(" or ")}`,
      "INVITE_STATE",
    );
  }
}

/**
 * MongoDB filter matching documents whose *effective* status is one of
 * `from` at `now`, so a conditional update applies the transition only if
 * nothing changed in between (and never on an expired invitation).
 */
export function effectiveStatusFilter(
  from: InvitationStatus[],
  now: Date = new Date(),
): Record<string, unknown> {
  const clauses: Record<string, unknown>[] = [];
  for (const status of from) {
    if (status === "pending") {
      clauses.push({ status: "pending" });
      clauses.push({
        status: { $in: [...ROUND_STATES] },
        $or: [{ roundExpiresAt: null }, { roundExpiresAt: { $lte: now } }],
      });
    } else if (IN_ROUND.has(status)) {
      clauses.push({ status, roundExpiresAt: { $gt: now } });
    }
  }
  return { expiresAt: { $gt: now }, $or: clauses };
}
