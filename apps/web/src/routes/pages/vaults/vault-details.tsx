import { zodResolver } from '@hookform/resolvers/zod';
import { useQueryClient } from '@tanstack/react-query';
import { updateVaultRequestSchema, type Vault } from '@termio/common';
import { useForm } from 'react-hook-form';
import { toast } from 'sonner';
import { FormField } from 'src/components/common/form-field';
import { SectionCard } from 'src/components/common/page';
import { Button } from 'src/components/ui/button';
import { Input } from 'src/components/ui/input';
import { ROLE_LABELS } from 'src/components/vaults/roles';
import { RotationPill } from 'src/components/vaults/rotation-pill';
import { errorMessage } from 'src/lib/api-error';
import { shortDate } from 'src/lib/format';
import { queryKeys } from 'src/lib/query-keys';
import { useRenameVault } from 'src/queries/vaults.queries';

export function VaultDetails({ vault }: { vault: Vault }) {
  const canRename = vault.kind === 'shared' && vault.me.role === 'owner';
  return (
    <SectionCard title="Vault details">
      {canRename && <RenameForm vault={vault} />}
      <dl className="grid grid-cols-[max-content_1fr] gap-x-6 gap-y-2.5 [&_dt]:text-muted-foreground">
        <dt>Type</dt>
        <dd>
          {vault.kind === 'personal'
            ? 'Personal: only you can open it'
            : 'Shared with its members'}
        </dd>
        <dt>Your role</dt>
        <dd>{ROLE_LABELS[vault.me.role]}</dd>
        <dt>Key version</dt>
        <dd className="flex flex-wrap items-center gap-2">
          {vault.keyVersion}
          {vault.rotationPending && <RotationPill />}
        </dd>
        <dt>Created</dt>
        <dd>{shortDate(vault.createdAt)}</dd>
      </dl>
      {vault.rotationPending && (
        <p className="mt-4 rounded-xl bg-warning/10 px-4 py-3 text-foreground">
          Someone left or was removed from this vault. The owner's Mac app
          replaces the vault key on its next sync, so they cannot read anything
          added from then on.
        </p>
      )}
      {vault.kind === 'personal' && (
        <p className="mt-4 text-muted-foreground">
          Your personal vault cannot be renamed or shared here.
        </p>
      )}
    </SectionCard>
  );
}

function RenameForm({ vault }: { vault: Vault }) {
  const queryClient = useQueryClient();
  const rename = useRenameVault();
  const form = useForm({
    resolver: zodResolver(updateVaultRequestSchema),
    values: { name: vault.name },
  });
  const onSubmit = form.handleSubmit((values) =>
    rename.mutate(
      { id: vault.id, ...values },
      {
        onSuccess: () => {
          toast.success('Vault renamed');
          void queryClient.invalidateQueries({
            queryKey: queryKeys.vaults.all,
          });
          void queryClient.invalidateQueries({ queryKey: queryKeys.invites });
        },
        onError: (error) => toast.error(errorMessage(error)),
      },
    ),
  );
  return (
    <form
      noValidate
      onSubmit={onSubmit}
      className="mb-6 flex flex-wrap items-end gap-2"
    >
      <FormField
        label="Vault name"
        error={form.formState.errors.name?.message}
        className="min-w-52 flex-1"
      >
        {(props) => <Input {...props} {...form.register('name')} />}
      </FormField>
      <Button
        type="submit"
        variant="outline"
        disabled={rename.isPending || !form.formState.isDirty}
      >
        {rename.isPending ? 'Saving…' : 'Rename'}
      </Button>
    </form>
  );
}
