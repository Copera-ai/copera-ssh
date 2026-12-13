import { zodResolver } from '@hookform/resolvers/zod';
import { useQueryClient } from '@tanstack/react-query';
import { changePasswordRequestSchema } from '@termio/common';
import { useForm } from 'react-hook-form';
import { toast } from 'sonner';
import { FormField } from 'src/components/common/form-field';
import { Button } from 'src/components/ui/button';
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from 'src/components/ui/dialog';
import { Input } from 'src/components/ui/input';
import { errorCodeOf, errorMessage } from 'src/lib/api-error';
import { queryKeys } from 'src/lib/query-keys';
import { useChangePassword } from 'src/queries/auth.queries';
import { z } from 'zod';

const schema = changePasswordRequestSchema
  .extend({ confirmPassword: z.string() })
  .refine((v) => v.newPassword === v.confirmPassword, {
    path: ['confirmPassword'],
    message: 'The passwords do not match',
  });

const EMPTY = { currentPassword: '', newPassword: '', confirmPassword: '' };

export function PasswordDialog({
  open,
  onOpenChange,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const queryClient = useQueryClient();
  const change = useChangePassword();
  const form = useForm({ resolver: zodResolver(schema), defaultValues: EMPTY });
  const { errors } = form.formState;

  const close = (next: boolean) => {
    if (!next) {
      form.reset(EMPTY);
      change.reset();
    }
    onOpenChange(next);
  };

  const onSubmit = form.handleSubmit(({ currentPassword, newPassword }) =>
    change.mutate(
      { currentPassword, newPassword },
      {
        onSuccess: () => {
          void queryClient.invalidateQueries({ queryKey: queryKeys.devices });
          toast.success('Password changed. Other sessions were signed out.');
          close(false);
        },
        onError: (error) => {
          if (errorCodeOf(error) === 'WRONG_PASSWORD') {
            form.setError('currentPassword', { message: errorMessage(error) });
          } else {
            toast.error(errorMessage(error));
          }
        },
      },
    ),
  );

  return (
    <Dialog open={open} onOpenChange={close}>
      <DialogContent className="sm:max-w-md">
        <form noValidate onSubmit={onSubmit} className="grid gap-5">
          <DialogHeader>
            <DialogTitle>Change password</DialogTitle>
            <DialogDescription>
              Every other session is signed out, in browsers and on your Macs.
              Your Macs keep their keys: sign in again there and they open your
              vaults without pairing.
            </DialogDescription>
          </DialogHeader>
          <FormField
            label="Current password"
            error={errors.currentPassword?.message}
          >
            {(props) => (
              <Input
                {...props}
                {...form.register('currentPassword')}
                type="password"
                autoComplete="current-password"
                autoFocus
              />
            )}
          </FormField>
          <FormField
            label="New password"
            error={errors.newPassword?.message}
            hint="At least 10 characters."
          >
            {(props) => (
              <Input
                {...props}
                {...form.register('newPassword')}
                type="password"
                autoComplete="new-password"
              />
            )}
          </FormField>
          <FormField
            label="Confirm new password"
            error={errors.confirmPassword?.message}
          >
            {(props) => (
              <Input
                {...props}
                {...form.register('confirmPassword')}
                type="password"
                autoComplete="new-password"
              />
            )}
          </FormField>
          <DialogFooter>
            <Button
              type="button"
              variant="outline"
              onClick={() => close(false)}
            >
              Cancel
            </Button>
            <Button type="submit" disabled={change.isPending}>
              {change.isPending ? 'Changing…' : 'Change password'}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
