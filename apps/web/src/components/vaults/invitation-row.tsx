import type { Invitation } from '@termio/common';
import { Mail } from 'lucide-react';
import { ListRow, TextAction } from 'src/components/common/page';
import { IconTile, Pill } from 'src/components/common/visuals';
import { shortDate, timeAgo } from 'src/lib/format';
import { isOpenInvitation, STATUS_INFO } from 'src/lib/invitations';

import { ROLE_LABELS } from './roles';

/** One invitation, seen by the owner (outgoing) or the invitee (incoming). */
export function InvitationRow({
  invitation,
  direction,
  onCancel,
  onDecline,
  showVault = true,
}: {
  invitation: Invitation;
  direction: 'incoming' | 'outgoing';
  onCancel?: () => void;
  onDecline?: () => void;
  showVault?: boolean;
}) {
  const status = STATUS_INFO[invitation.status];
  const open = isOpenInvitation(invitation);
  const who =
    direction === 'incoming'
      ? `From ${invitation.inviterEmail}`
      : `To ${invitation.inviteeEmail}`;
  const when = open
    ? `expires ${shortDate(invitation.expiresAt)}`
    : `sent ${timeAgo(invitation.createdAt)}`;

  return (
    <ListRow
      className={open ? undefined : 'opacity-75'}
      leading={<IconTile icon={Mail} />}
      title={
        <>
          <span className="truncate font-medium">
            {showVault ? invitation.vaultName : invitation.inviteeEmail}
          </span>
          <Pill tone={status.tone}>{status.label}</Pill>
        </>
      }
      subtitle={
        <>
          {showVault ? `${who} · ` : ''}
          {ROLE_LABELS[invitation.role]} · {when}
        </>
      }
      trailing={
        open && direction === 'outgoing' && onCancel ? (
          <TextAction tone="danger" onClick={onCancel}>
            Cancel
          </TextAction>
        ) : open && direction === 'incoming' && onDecline ? (
          <TextAction tone="danger" onClick={onDecline}>
            Decline
          </TextAction>
        ) : null
      }
    />
  );
}
