import { zodResolver } from '@hookform/resolvers/zod';
import { useQueryClient } from '@tanstack/react-query';
import { type User, updateMeRequestSchema } from '@termio/common';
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
import { errorMessage } from 'src/lib/api-error';
import { queryKeys } from 'src/lib/query-keys';
import { useUpdateMe } from 'src/queries/auth.queries';
import { useAuthStore } from 'src/stores/auth.store';

export function ProfileDialog({
  user,
  open,
  onOpenChange,
}: {
  user: User;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const queryClient = useQueryClient();
  const updateMe = useUpdateMe();
  const form = useForm({
    resolver: zodResolver(updateMeRequestSchema),
    values: { name: user.name },
  });

  const onSubmit = form.handleSubmit((values) =>
    updateMe.mutate(values, {
      onSuccess: (next) => {
        queryClient.setQueryData(queryKeys.me, next);
        useAuthStore.getState().setUser(next);
        // Member lists show this name too.
        void queryClient.invalidateQueries({ queryKey: queryKeys.vaults.all });
        toast.success('Name updated');
        onOpenChange(false);
      },
      onError: (error) => toast.error(errorMessage(error)),
    }),
  );

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-md">
        <form noValidate onSubmit={onSubmit} className="grid gap-5">
          <DialogHeader>
            <DialogTitle>Edit profile</DialogTitle>
            <DialogDescription>
              Your name is shown to the people you share vaults with.
            </DialogDescription>
          </DialogHeader>
          <FormField label="Name" error={form.formState.errors.name?.message}>
            {(props) => (
              <Input
                {...props}
                {...form.register('name')}
                autoComplete="name"
              />
            )}
          </FormField>
          <FormField
            label="Email"
            hint="Your email is your sign-in and cannot be changed here."
          >
            {(props) => (
              <Input {...props} value={user.email} readOnly disabled />
            )}
          </FormField>
          <DialogFooter>
            <Button
              type="button"
              variant="outline"
              onClick={() => onOpenChange(false)}
            >
              Cancel
            </Button>
            <Button type="submit" disabled={updateMe.isPending}>
              {updateMe.isPending ? 'Saving…' : 'Save'}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
