import { zodResolver } from '@hookform/resolvers/zod';
import { useQueryClient } from '@tanstack/react-query';
import {
  createInvitationRequestSchema,
  MEMBER_ROLES,
  type Vault,
} from '@termio/common';
import { useForm } from 'react-hook-form';
import { toast } from 'sonner';
import { FormField, NativeSelect } from 'src/components/common/form-field';
import { Button } from 'src/components/ui/button';
import { Input } from 'src/components/ui/input';
import { errorMessage } from 'src/lib/api-error';
import { queryKeys } from 'src/lib/query-keys';
import { useCreateInvite } from 'src/queries/invites.queries';
import { z } from 'zod';

import { ROLE_LABELS } from './roles';

const schema = createInvitationRequestSchema.extend({
  vaultId: z.string().min(1, 'Choose a vault'),
});

/**
 * Invites an existing account to a shared vault the caller owns. The
 * invitee accepts, and both compare a security code, in the Mac apps.
 */
export function InviteForm({
  vaults,
  onInvited,
}: {
  /** Shared vaults the caller owns; one means no vault picker. */
  vaults: Vault[];
  onInvited?: () => void;
}) {
  const queryClient = useQueryClient();
  const invite = useCreateInvite();
  const form = useForm({
    resolver: zodResolver(schema),
    defaultValues: {
      email: '',
      role: 'editor' as const,
      vaultId: vaults.length === 1 ? (vaults[0]?.id ?? '') : '',
    },
  });
  const { errors } = form.formState;

  const onSubmit = form.handleSubmit((values) =>
    invite.mutate(values, {
      onSuccess: (created) => {
        toast.success(`Invitation sent to ${created.inviteeEmail}`);
        form.reset({ ...values, email: '' });
        void queryClient.invalidateQueries({ queryKey: queryKeys.invites });
        onInvited?.();
      },
      onError: (error) => toast.error(errorMessage(error)),
    }),
  );

  return (
    <form noValidate onSubmit={onSubmit} className="grid gap-3">
      {vaults.length > 1 && (
        <FormField label="Vault" error={errors.vaultId?.message}>
          {(props) => (
            <NativeSelect {...props} {...form.register('vaultId')}>
              <option value="">Choose a shared vault…</option>
              {vaults.map((vault) => (
                <option key={vault.id} value={vault.id}>
                  {vault.name}
                </option>
              ))}
            </NativeSelect>
          )}
        </FormField>
      )}
      <div className="flex flex-wrap items-start gap-2">
        <FormField
          label={<span className="sr-only">Email</span>}
          error={errors.email?.message}
          className="min-w-52 flex-1 gap-0"
        >
          {(props) => (
            <Input
              {...props}
              {...form.register('email')}
              type="email"
              placeholder="Email of an existing account"
              autoComplete="off"
            />
          )}
        </FormField>
        <label className="sr-only" htmlFor="invite-role">
          Role
        </label>
        <NativeSelect
          id="invite-role"
          className="w-28"
          {...form.register('role')}
        >
          {MEMBER_ROLES.map((role) => (
            <option key={role} value={role}>
              {ROLE_LABELS[role]}
            </option>
          ))}
        </NativeSelect>
        <Button type="submit" disabled={invite.isPending}>
          {invite.isPending ? 'Inviting…' : 'Invite'}
        </Button>
      </div>
    </form>
  );
}
