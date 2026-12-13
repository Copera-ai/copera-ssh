import { useQueryClient } from '@tanstack/react-query';
import type { Invitation } from '@termio/common';
import { toast } from 'sonner';
import { errorMessage } from 'src/lib/api-error';
import { queryKeys } from 'src/lib/query-keys';

import { useCancelInvite, useDeclineInvite } from './invites.queries';

/** Cancel (owner) and decline (invitee) with toasts and list refresh. */
export function useInviteActions() {
  const queryClient = useQueryClient();
  const cancel = useCancelInvite();
  const decline = useDeclineInvite();
  const done = (message: string) => {
    toast.success(message);
    void queryClient.invalidateQueries({ queryKey: queryKeys.invites });
  };
  return {
    cancel: (invitation: Invitation) =>
      cancel.mutateAsync(invitation.id, {
        onSuccess: () => done('Invitation cancelled'),
        onError: (error) => toast.error(errorMessage(error)),
      }),
    decline: (invitation: Invitation) =>
      decline.mutateAsync(invitation.id, {
        onSuccess: () => done('Invitation declined'),
        onError: (error) => toast.error(errorMessage(error)),
      }),
  };
}
