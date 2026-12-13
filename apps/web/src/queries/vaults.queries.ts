import type { MemberRole, UpdateVaultRequest } from '@termio/common';
import { createMutation, createQuery } from 'react-query-kit';
import { queryKeys } from 'src/lib/query-keys';
import { VaultsService } from 'src/services/vaults.service';

export const useVaults = createQuery({
  queryKey: queryKeys.vaults.list,
  fetcher: () => VaultsService.list(),
});

export const useVault = createQuery({
  queryKey: queryKeys.vaults.detail,
  fetcher: ({ id }: { id: string }) => VaultsService.get(id),
});

export const useVaultMembers = createQuery({
  queryKey: queryKeys.vaults.members,
  fetcher: ({ id }: { id: string }) => VaultsService.members(id),
});

export const useRenameVault = createMutation({
  mutationFn: ({ id, ...body }: { id: string } & UpdateVaultRequest) =>
    VaultsService.rename(id, body),
});

export const useSetMemberRole = createMutation({
  mutationFn: ({
    id,
    userId,
    role,
  }: {
    id: string;
    userId: string;
    role: MemberRole;
  }) => VaultsService.setRole(id, userId, role),
});

export const useRemoveMember = createMutation({
  mutationFn: ({ id, userId }: { id: string; userId: string }) =>
    VaultsService.removeMember(id, userId),
});

export const useLeaveVault = createMutation({
  mutationFn: VaultsService.leave,
});
