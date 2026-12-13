import type { CreateInvitationRequest } from '@termio/common';
import { createMutation, createQuery } from 'react-query-kit';
import { queryKeys } from 'src/lib/query-keys';
import { InvitesService } from 'src/services/invites.service';

export const useInvites = createQuery({
  queryKey: queryKeys.invites,
  fetcher: () => InvitesService.list(),
});

export const useCreateInvite = createMutation({
  mutationFn: ({
    vaultId,
    ...body
  }: { vaultId: string } & CreateInvitationRequest) =>
    InvitesService.create(vaultId, body),
});

export const useCancelInvite = createMutation({
  mutationFn: InvitesService.cancel,
});
export const useDeclineInvite = createMutation({
  mutationFn: InvitesService.decline,
});
