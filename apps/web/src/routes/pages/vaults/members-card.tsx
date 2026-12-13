import { useQueryClient } from '@tanstack/react-query';
import {
  MEMBER_ROLES,
  type Member,
  type MemberRole,
  type Vault,
} from '@termio/common';
import { Crown, Users } from 'lucide-react';
import { useState } from 'react';
import { toast } from 'sonner';
import { ConfirmDialog } from 'src/components/common/confirm-dialog';
import { NativeSelect } from 'src/components/common/form-field';
import { ListRow, SectionCard, TextAction } from 'src/components/common/page';
import { EmptyState, QueryView } from 'src/components/common/states';
import { Avatar, Pill } from 'src/components/common/visuals';
import { InviteForm } from 'src/components/vaults/invite-form';
import { ROLE_HINTS, ROLE_LABELS } from 'src/components/vaults/roles';
import { config } from 'src/config';
import { errorMessage } from 'src/lib/api-error';
import { shortDate } from 'src/lib/format';
import { queryKeys } from 'src/lib/query-keys';
import {
  useRemoveMember,
  useSetMemberRole,
  useVaultMembers,
} from 'src/queries/vaults.queries';

const byRoleThenName = (a: Member, b: Member) =>
  a.role === 'owner'
    ? -1
    : b.role === 'owner'
      ? 1
      : a.name.localeCompare(b.name);

export function MembersCard({ vault }: { vault: Vault }) {
  const queryClient = useQueryClient();
  const members = useVaultMembers({ variables: { id: vault.id } });
  const setRole = useSetMemberRole();
  const removeMember = useRemoveMember();
  const [target, setTarget] = useState<Member | null>(null);
  const isOwner = vault.me.role === 'owner';
  const manage = isOwner && vault.kind === 'shared';

  const refresh = () =>
    queryClient.invalidateQueries({ queryKey: queryKeys.vaults.all });

  const changeRole = (member: Member, role: MemberRole) =>
    setRole.mutate(
      { id: vault.id, userId: member.userId, role },
      {
        onSuccess: () => {
          toast.success(
            `${member.name} is now ${ROLE_LABELS[role].toLowerCase()}`,
          );
          void refresh();
        },
        onError: (error) => toast.error(errorMessage(error)),
      },
    );

  const remove = (member: Member) =>
    removeMember.mutateAsync(
      { id: vault.id, userId: member.userId },
      {
        onSuccess: () => {
          toast.success(`${member.name} was removed`);
          void refresh();
        },
        onError: (error) => toast.error(errorMessage(error)),
      },
    );

  return (
    <SectionCard title="Members">
      {manage && (
        <div className="mb-6">
          <InviteForm vaults={[vault]} />
        </div>
      )}
      <QueryView
        query={members}
        isEmpty={(list) => list.length === 0}
        empty={<EmptyState icon={Users} title="No members" />}
      >
        {(list) => (
          <ul className="flex flex-col gap-3">
            {[...list].sort(byRoleThenName).map((member) => {
              const you = member.userId === vault.me.userId;
              const editable = manage && member.role !== 'owner';
              return (
                <li key={member.userId}>
                  <ListRow
                    className="bg-background"
                    leading={<Avatar name={member.name} />}
                    title={
                      <>
                        <span className="truncate font-medium">
                          {member.name}
                        </span>
                        {you && <Pill tone="primary">You</Pill>}
                        {member.role === 'owner' && (
                          <Pill tone="success" icon={Crown}>
                            Owner
                          </Pill>
                        )}
                      </>
                    }
                    subtitle={
                      <>
                        {member.email} · joined {shortDate(member.joinedAt)}
                      </>
                    }
                    trailing={
                      editable ? (
                        <>
                          <label
                            className="sr-only"
                            htmlFor={`role-${member.userId}`}
                          >
                            Role of {member.name}
                          </label>
                          <NativeSelect
                            id={`role-${member.userId}`}
                            className="w-28 bg-raised"
                            value={member.role}
                            title={ROLE_HINTS[member.role]}
                            disabled={setRole.isPending}
                            onChange={(event) =>
                              changeRole(
                                member,
                                event.target.value as MemberRole,
                              )
                            }
                          >
                            {MEMBER_ROLES.map((role) => (
                              <option key={role} value={role}>
                                {ROLE_LABELS[role]}
                              </option>
                            ))}
                          </NativeSelect>
                          <TextAction
                            tone="danger"
                            onClick={() => setTarget(member)}
                          >
                            Remove
                          </TextAction>
                        </>
                      ) : member.role !== 'owner' ? (
                        <span
                          className="text-muted-foreground"
                          title={ROLE_HINTS[member.role]}
                        >
                          {ROLE_LABELS[member.role]}
                        </span>
                      ) : null
                    }
                  />
                </li>
              );
            })}
          </ul>
        )}
      </QueryView>

      <ConfirmDialog
        open={target !== null}
        onOpenChange={(open) => !open && setTarget(null)}
        title={`Remove ${target?.name ?? 'member'}?`}
        confirmLabel="Remove"
        description={
          <>
            <p>
              {target?.name} loses access to “{vault.name}” right away. Your{' '}
              {config.brand.name} app on your Mac then replaces the vault key on
              its next sync, so nothing added later can be read with the old
              one.
            </p>
            <p>
              They may have kept copies of what they could already see, such as
              passwords or keys. Change those if that matters.
            </p>
          </>
        }
        onConfirm={() => (target ? remove(target) : Promise.resolve())}
      />
    </SectionCard>
  );
}
