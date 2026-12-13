import type { Vault } from '@termio/common';
import { ArrowLeft, KeyRound } from 'lucide-react';
import { useState } from 'react';
import { Link, useNavigate, useParams } from 'react-router';
import { toast } from 'sonner';
import { ConfirmDialog } from 'src/components/common/confirm-dialog';
import { Page, SectionCard, SettingRow } from 'src/components/common/page';
import { EmptyState, QueryView } from 'src/components/common/states';
import { Button } from 'src/components/ui/button';
import { InvitationRow } from 'src/components/vaults/invitation-row';
import {
  type InviteAction,
  InviteActionDialog,
} from 'src/components/vaults/invite-confirm';
import { config } from 'src/config';
import { errorMessage } from 'src/lib/api-error';
import { isOpenInvitation } from 'src/lib/invitations';
import { queryClient } from 'src/lib/query-client';
import { queryKeys } from 'src/lib/query-keys';
import { useInviteActions } from 'src/queries/invite-actions';
import { useInvites } from 'src/queries/invites.queries';
import { useLeaveVault, useVault } from 'src/queries/vaults.queries';

import { MembersCard } from './members-card';
import { VaultDetails } from './vault-details';

export function VaultPage() {
  const { vaultId = '' } = useParams();
  const vault = useVault({ variables: { id: vaultId } });

  return (
    <Page
      title={vault.data?.name ?? 'Vault'}
      actions={
        <Button variant="ghost" size="sm" asChild>
          <Link to="/vaults">
            <ArrowLeft />
            All vaults
          </Link>
        </Button>
      }
    >
      <QueryView query={vault}>
        {(data) => (
          <>
            <VaultDetails vault={data} />
            <MembersCard vault={data} />
            {data.kind === 'shared' && data.me.role === 'owner' && (
              <PendingInvitations vault={data} />
            )}
            {data.kind === 'shared' && data.me.role !== 'owner' && (
              <LeaveCard vault={data} />
            )}
          </>
        )}
      </QueryView>
    </Page>
  );
}

function PendingInvitations({ vault }: { vault: Vault }) {
  const invites = useInvites();
  const actions = useInviteActions();
  const [action, setAction] = useState<InviteAction | null>(null);
  const brand = config.brand.name;
  return (
    <SectionCard title="Pending invitations">
      <p className="-mt-2 mb-4 text-muted-foreground">
        Invited people accept in the {brand} app on their Mac. Then you both
        compare a security code in your Mac apps before they get access.
      </p>
      <QueryView
        query={invites}
        isEmpty={(data) =>
          !data.outgoing.some(
            (i) => i.vaultId === vault.id && isOpenInvitation(i),
          )
        }
        empty={
          <EmptyState
            icon={KeyRound}
            title="No pending invitations"
            description="Invite someone above by the email of their account."
          />
        }
      >
        {(data) => (
          <ul className="flex flex-col gap-3">
            {data.outgoing
              .filter((i) => i.vaultId === vault.id && isOpenInvitation(i))
              .map((invitation) => (
                <li key={invitation.id}>
                  <InvitationRow
                    invitation={invitation}
                    direction="outgoing"
                    showVault={false}
                    onCancel={() => setAction({ kind: 'cancel', invitation })}
                  />
                </li>
              ))}
          </ul>
        )}
      </QueryView>
      <InviteActionDialog
        action={action}
        onClose={() => setAction(null)}
        onConfirm={(a) => actions.cancel(a.invitation)}
      />
    </SectionCard>
  );
}

function LeaveCard({ vault }: { vault: Vault }) {
  const navigate = useNavigate();
  const leave = useLeaveVault();
  const [confirming, setConfirming] = useState(false);
  const onLeave = () =>
    leave.mutateAsync(vault.id, {
      onSuccess: () => {
        toast.success(`You left “${vault.name}”`);
        queryClient.removeQueries({ queryKey: queryKeys.vaults.detail });
        void queryClient.invalidateQueries({ queryKey: queryKeys.vaults.all });
        navigate('/vaults', { replace: true });
      },
      onError: (error) => toast.error(errorMessage(error)),
    });
  return (
    <SectionCard>
      <SettingRow
        title="Leave this vault"
        description="You lose access right away. To come back, the owner has to invite you again."
        control={
          <Button variant="destructive" onClick={() => setConfirming(true)}>
            Leave vault
          </Button>
        }
      />
      <ConfirmDialog
        open={confirming}
        onOpenChange={setConfirming}
        title={`Leave “${vault.name}”?`}
        confirmLabel="Leave vault"
        description={
          <p>
            Its items disappear from your Macs on their next sync, and the
            owner's app replaces the vault key.
          </p>
        }
        onConfirm={onLeave}
      />
    </SectionCard>
  );
}
