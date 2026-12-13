import type { CreateInvitationRequest } from '@termio/common';

import { getBackend } from './backend';

export const list = async () => (await getBackend()).invites.list();
export const create = async (vaultId: string, body: CreateInvitationRequest) =>
  (await getBackend()).invites.create(vaultId, body);
export const cancel = async (id: string) =>
  (await getBackend()).invites.cancel(id);
export const decline = async (id: string) =>
  (await getBackend()).invites.decline(id);

export * as InvitesService from './invites.service';
