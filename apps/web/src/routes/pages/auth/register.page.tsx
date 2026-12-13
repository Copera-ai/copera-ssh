import { zodResolver } from '@hookform/resolvers/zod';
import { registerRequestSchema } from '@termio/common';
import { useForm } from 'react-hook-form';
import { Link } from 'react-router';
import { AuthLayout, authInputClass } from 'src/components/auth/auth-layout';
import { FormField } from 'src/components/common/form-field';
import { LoadingState } from 'src/components/common/states';
import { Button } from 'src/components/ui/button';
import { Input } from 'src/components/ui/input';
import { config } from 'src/config';
import { errorCodeOf, errorMessage } from 'src/lib/api-error';
import { browserDeviceName } from 'src/lib/browser-device';
import { startSession } from 'src/lib/session';
import { useHealth, useRegister } from 'src/queries/auth.queries';

const schema = registerRequestSchema.pick({
  name: true,
  email: true,
  password: true,
});

/**
 * Sign-up follows `registrationOpen` from `/health`; a `403
 * REGISTRATION_CLOSED` (mode changed since, or health unavailable) shows the
 * same closed state.
 */
export function RegisterPage() {
  const register = useRegister();
  const health = useHealth();
  const form = useForm({
    resolver: zodResolver(schema),
    defaultValues: { name: '', email: '', password: '' },
  });
  const { errors } = form.formState;
  const closed =
    health.data?.registrationOpen === false ||
    errorCodeOf(register.error) === 'REGISTRATION_CLOSED';

  const onSubmit = form.handleSubmit((values) =>
    register.mutate(
      {
        ...values,
        platform: 'web',
        deviceName: browserDeviceName(navigator.userAgent),
        appVersion: config.version,
      },
      { onSuccess: startSession },
    ),
  );

  const footer = (
    <>
      Already have an account?{' '}
      <Link to="/login" className="font-bold text-primary hover:underline">
        Sign in
      </Link>
    </>
  );

  if (health.isPending) {
    return (
      <AuthLayout title="Create your account" footer={footer}>
        <LoadingState className="py-6" />
      </AuthLayout>
    );
  }

  if (closed) {
    return (
      <AuthLayout title="Registration is closed" footer={footer}>
        <p className="text-center text-muted-foreground">
          Registration is closed on this server. Ask its administrator to create
          an account for you.
        </p>
      </AuthLayout>
    );
  }

  return (
    <AuthLayout title="Create your account" footer={footer}>
      <form noValidate onSubmit={onSubmit} className="grid gap-4">
        <FormField label="Name" error={errors.name?.message}>
          {(props) => (
            <Input
              {...props}
              {...form.register('name')}
              autoComplete="name"
              autoFocus
              className={authInputClass}
            />
          )}
        </FormField>
        <FormField label="Email" error={errors.email?.message}>
          {(props) => (
            <Input
              {...props}
              {...form.register('email')}
              type="email"
              autoComplete="username"
              className={authInputClass}
            />
          )}
        </FormField>
        <FormField
          label="Password"
          error={errors.password?.message}
          hint="At least 10 characters. This signs you in; your vault keys are created separately in the Mac app."
        >
          {(props) => (
            <Input
              {...props}
              {...form.register('password')}
              type="password"
              autoComplete="new-password"
              className={authInputClass}
            />
          )}
        </FormField>
        {register.isError && !closed && (
          <p role="alert" className="text-sm text-destructive">
            {errorMessage(register.error)}
          </p>
        )}
        <Button
          type="submit"
          className="mt-2 h-10 rounded-[10px] font-semibold"
          disabled={register.isPending}
        >
          {register.isPending ? 'Creating account…' : 'Create account'}
        </Button>
      </form>
    </AuthLayout>
  );
}
