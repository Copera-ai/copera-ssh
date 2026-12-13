import type { Invitation, InvitationStatus } from '@termio/common';

const OPEN: ReadonlySet<InvitationStatus> = new Set([
  'pending',
  'accepted',
  'responded',
  'revealed',
]);

export const isOpenInvitation = (invitation: Invitation) =>
  OPEN.has(invitation.status);

export type StatusTone =
  | 'neutral'
  | 'primary'
  | 'success'
  | 'warning'
  | 'danger';

/** Label and tone per status. In-progress rounds happen in the Mac apps. */
export const STATUS_INFO: Record<
  InvitationStatus,
  { label: string; tone: StatusTone }
> = {
  pending: { label: 'Pending', tone: 'primary' },
  accepted: { label: 'Verifying', tone: 'warning' },
  responded: { label: 'Verifying', tone: 'warning' },
  revealed: { label: 'Verifying', tone: 'warning' },
  completed: { label: 'Joined', tone: 'success' },
  declined: { label: 'Declined', tone: 'neutral' },
  cancelled: { label: 'Cancelled', tone: 'neutral' },
  expired: { label: 'Expired', tone: 'neutral' },
};
