import type { Invitation } from '@termio/common';
import { ConfirmDialog } from 'src/components/common/confirm-dialog';

export type InviteAction = {
  kind: 'cancel' | 'decline';
  invitation: Invitation;
};

/** Confirms cancelling (owner) or declining (invitee) an invitation. */
export function InviteActionDialog({
  action,
  onClose,
  onConfirm,
}: {
  action: InviteAction | null;
  onClose: () => void;
  onConfirm: (action: InviteAction) => Promise<unknown>;
}) {
  const cancel = action?.kind === 'cancel';
  return (
    <ConfirmDialog
      open={action !== null}
      onOpenChange={(open) => !open && onClose()}
      title={cancel ? 'Cancel this invitation?' : 'Decline this invitation?'}
      confirmLabel={cancel ? 'Cancel invitation' : 'Decline'}
      description={
        <p>
          {cancel
            ? `${action?.invitation.inviteeEmail} will no longer be able to join “${action?.invitation.vaultName}” with it. You can invite them again later.`
            : `You will not join “${action?.invitation.vaultName}”. The owner can invite you again later.`}
        </p>
      }
      onConfirm={() => (action ? onConfirm(action) : Promise.resolve())}
    />
  );
}
