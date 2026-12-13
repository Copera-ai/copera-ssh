import type { Invitation } from '@termio/common';
import { Inbox, Info, Send } from 'lucide-react';
import { useState } from 'react';
import { Page, SectionCard } from 'src/components/common/page';
import { EmptyState, QueryView } from 'src/components/common/states';
import { InvitationRow } from 'src/components/vaults/invitation-row';
import {
  type InviteAction,
  InviteActionDialog,
} from 'src/components/vaults/invite-confirm';
import { InviteForm } from 'src/components/vaults/invite-form';
import { config } from 'src/config';
import { isOpenInvitation } from 'src/lib/invitations';
import { useInviteActions } from 'src/queries/invite-actions';
import { useInvites } from 'src/queries/invites.queries';
import { useVaults } from 'src/queries/vaults.queries';

/** Open invitations first, then newest first. */
const ordered = (list: Invitation[]) =>
  [...list].sort(
    (a, b) =>
      Number(isOpenInvitation(b)) - Number(isOpenInvitation(a)) ||
      b.createdAt.localeCompare(a.createdAt),
  );

export function InvitationsPage() {
  const invites = useInvites();
  const vaults = useVaults();
  const actions = useInviteActions();
  const [action, setAction] = useState<InviteAction | null>(null);
  const brand = config.brand.name;
  const ownedShared =
    vaults.data?.filter((v) => v.kind === 'shared' && v.me.role === 'owner') ??
    [];
  const waiting = invites.data?.incoming.filter(isOpenInvitation).length ?? 0;

  return (
    <Page
      title="Invitations"
      description="Invitations to share vaults, sent and received."
    >
      {waiting > 0 && (
        <div className="flex gap-3 rounded-3xl bg-primary/10 px-6 py-5">
          <Info className="mt-0.5 size-5 shrink-0 text-primary" />
          <p>
            <span className="font-bold">
              Open {brand} on your Mac to accept and verify{' '}
              {waiting === 1 ? 'this invitation' : 'these invitations'}.
            </span>{' '}
            Accepting happens there because you and the owner compare a security
            code that proves nobody swapped your keys. This website holds no
            keys, so it can only decline.
          </p>
        </div>
      )}

      <SectionCard title="Received">
        <QueryView
          query={invites}
          isEmpty={(data) => data.incoming.length === 0}
          empty={
            <EmptyState
              icon={Inbox}
              title="No invitations for you"
              description="When someone shares a vault with you, it shows up here and in the Mac app."
            />
          }
        >
          {(data) => (
            <ul className="flex flex-col gap-3">
              {ordered(data.incoming).map((invitation) => (
                <li key={invitation.id}>
                  <InvitationRow
                    invitation={invitation}
                    direction="incoming"
                    onDecline={() => setAction({ kind: 'decline', invitation })}
                  />
                </li>
              ))}
            </ul>
          )}
        </QueryView>
      </SectionCard>

      <SectionCard title="Sent">
        {ownedShared.length > 0 && (
          <div className="mb-6">
            <p className="mb-3 text-muted-foreground">
              Invite someone with an account on this server. They accept in
              their Mac app, then you both confirm a security code in yours.
            </p>
            <InviteForm vaults={ownedShared} />
          </div>
        )}
        <QueryView
          query={invites}
          isEmpty={(data) => data.outgoing.length === 0}
          empty={
            <EmptyState
              icon={Send}
              title="No invitations sent"
              description={
                ownedShared.length > 0
                  ? 'Invitations you send appear here with their status.'
                  : `Create a shared vault in the ${brand} app on your Mac, then invite people to it here or there.`
              }
            />
          }
        >
          {(data) => (
            <ul className="flex flex-col gap-3">
              {ordered(data.outgoing).map((invitation) => (
                <li key={invitation.id}>
                  <InvitationRow
                    invitation={invitation}
                    direction="outgoing"
                    onCancel={() => setAction({ kind: 'cancel', invitation })}
                  />
                </li>
              ))}
            </ul>
          )}
        </QueryView>
      </SectionCard>

      <InviteActionDialog
        action={action}
        onClose={() => setAction(null)}
        onConfirm={(a) =>
          a.kind === 'cancel'
            ? actions.cancel(a.invitation)
            : actions.decline(a.invitation)
        }
      />
    </Page>
  );
}
