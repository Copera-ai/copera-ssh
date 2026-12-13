import type { RotateVaultRequest, VaultGrant } from "@termio/common";

import { HTTP400Error, HTTP409Error } from "../../infra/http-errors.js";

/** Server state the rotation is checked against (read inside the transaction). */
export interface RotationState {
  ownerId: string;
  keyVersion: number;
  memberIds: string[];
  /** Live (non-tombstone) items: id → current rev. */
  liveItems: Map<string, number>;
}

export type RotationInput = Omit<RotateVaultRequest, "removeUserIds"> & {
  removeUserIds: string[];
};

const mismatch = (message: string) =>
  new HTTP409Error(message, "ROTATION_MISMATCH");

/**
 * Completeness checks of docs/E2E.md §9.2, pure. Throws on the first
 * violation; returns the members that remain and the grants keyed by user.
 */
export function checkRotation(
  state: RotationState,
  input: RotationInput,
): { remaining: string[]; grants: Map<string, VaultGrant> } {
  if (input.fromKeyVersion !== state.keyVersion) {
    throw new HTTP409Error(
      `The vault is at keyVersion ${state.keyVersion}`,
      "KEY_VERSION_MISMATCH",
      { keyVersion: state.keyVersion },
    );
  }
  if (input.keyVersion !== input.fromKeyVersion + 1) {
    throw new HTTP400Error(
      "keyVersion must be fromKeyVersion + 1",
      "INVALID_GRANT",
    );
  }

  const members = new Set(state.memberIds);
  const removed = new Set(input.removeUserIds);
  for (const userId of removed) {
    if (userId === state.ownerId) throw mismatch("The owner cannot be removed");
    if (!members.has(userId)) throw mismatch(`${userId} is not a member`);
  }
  const remaining = state.memberIds.filter((id) => !removed.has(id));

  const grants = new Map<string, VaultGrant>();
  for (const grant of input.grants) {
    if (
      grant.keyVersion !== input.keyVersion ||
      grant.granterId !== state.ownerId
    ) {
      throw new HTTP400Error(
        "Every grant must be by the owner at the new keyVersion",
        "INVALID_GRANT",
      );
    }
    if (grants.has(grant.userId))
      throw mismatch(`Two grants for ${grant.userId}`);
    grants.set(grant.userId, grant);
  }
  for (const userId of remaining) {
    if (!grants.has(userId))
      throw mismatch(`Missing grant for member ${userId}`);
  }
  if (grants.size !== remaining.length) {
    throw mismatch("Grants must cover exactly the remaining members");
  }

  const seen = new Set<string>();
  const conflicts: { id: string; rev: number }[] = [];
  for (const item of input.items) {
    if (seen.has(item.id)) throw mismatch(`Item ${item.id} appears twice`);
    seen.add(item.id);
    const rev = state.liveItems.get(item.id);
    if (rev === undefined) throw mismatch(`Item ${item.id} is not a live item`);
    if (rev !== item.baseRev) conflicts.push({ id: item.id, rev });
  }
  for (const id of state.liveItems.keys()) {
    if (!seen.has(id)) throw mismatch(`Missing live item ${id}`);
  }
  if (conflicts.length > 0) {
    throw new HTTP409Error(
      "Some items changed; resync and retry",
      "VERSION_CONFLICT",
      {
        conflicts,
      },
    );
  }
  return { remaining, grants };
}
