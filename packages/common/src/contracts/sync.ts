import type { InvitationStatus } from "./invites.js";
import type { PairingRequest } from "./keys.js";

/**
 * GET /sync/events (Server-Sent Events). Each message is
 * `event: <name>\ndata: <json>\n\n`; a `: ping` comment every 25 s.
 */

/** A vault's `changeSeq` moved (item write, batch, rotation). Pull changes. */
export interface VaultEvent {
  vaultId: string;
  changeSeq: number;
}

export const MEMBERSHIP_REASONS = [
  "created",
  "updated",
  "deleted",
  "member-added",
  "member-removed",
  "member-left",
  "role-changed",
  "pin-updated",
  "rotated",
] as const;
export type MembershipReason = (typeof MEMBERSHIP_REASONS)[number];

/** Vault metadata or membership changed. Refetch `GET /vaults`. */
export interface MembershipEvent {
  vaultId: string;
  reason: MembershipReason;
  /** The member the change is about, when there is one. */
  userId: string | null;
}

/** An invitation the caller is party to changed. Refetch it. */
export interface InviteEvent {
  id: string;
  vaultId: string;
  status: InvitationStatus;
}

export interface SyncEventMap {
  vault: VaultEvent;
  membership: MembershipEvent;
  invite: InviteEvent;
  pairing: PairingRequest;
}

export type SyncEventName = keyof SyncEventMap;
