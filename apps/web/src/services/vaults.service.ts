import type { MemberRole, UpdateVaultRequest } from '@termio/common';

import { getBackend } from './backend';

export const list = async () => (await getBackend()).vaults.list();
export const get = async (id: string) => (await getBackend()).vaults.get(id);
export const rename = async (id: string, body: UpdateVaultRequest) =>
  (await getBackend()).vaults.rename(id, body);
export const members = async (id: string) =>
  (await getBackend()).vaults.members(id);
export const setRole = async (id: string, userId: string, role: MemberRole) =>
  (await getBackend()).vaults.setRole(id, userId, role);
export const removeMember = async (id: string, userId: string) =>
  (await getBackend()).vaults.removeMember(id, userId);
export const leave = async (id: string) =>
  (await getBackend()).vaults.leave(id);

export * as VaultsService from './vaults.service';
