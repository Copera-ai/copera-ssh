import { Device } from "./Device.model.js";
import { Invitation } from "./Invitation.model.js";
import { Item } from "./Item.model.js";
import { KeyBundle } from "./KeyBundle.model.js";
import { PairingRequest } from "./PairingRequest.model.js";
import { RefreshToken } from "./RefreshToken.model.js";
import { Session } from "./Session.model.js";
import { User } from "./User.model.js";
import { Vault } from "./Vault.model.js";
import { VaultMember } from "./VaultMember.model.js";

export {
  Device,
  Invitation,
  Item,
  KeyBundle,
  PairingRequest,
  RefreshToken,
  Session,
  User,
  Vault,
  VaultMember,
};

const ALL_MODELS = [
  User,
  Device,
  Session,
  RefreshToken,
  KeyBundle,
  PairingRequest,
  Vault,
  VaultMember,
  Item,
  Invitation,
];

/**
 * Creates every collection and index up front: collections cannot be
 * created implicitly inside a transaction on every server version, and the
 * unique indexes are part of the invariants.
 */
export async function ensureModels(): Promise<void> {
  for (const model of ALL_MODELS) {
    await model.createCollection().catch(() => undefined);
    await model.syncIndexes();
  }
}
