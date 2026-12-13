import { zodResolver } from '@hookform/resolvers/zod';
import { loginRequestSchema } from '@termio/common';
import { useForm } from 'react-hook-form';
import { Link } from 'react-router';
import { AuthLayout, authInputClass } from 'src/components/auth/auth-layout';
import { FormField } from 'src/components/common/form-field';
import { Button } from 'src/components/ui/button';
import { Input } from 'src/components/ui/input';
import { config } from 'src/config';
import { errorMessage } from 'src/lib/api-error';
import { browserDeviceName } from 'src/lib/browser-device';
import { startSession } from 'src/lib/session';
import { useHealth, useLogin } from 'src/queries/auth.queries';
import { useAuthStore } from 'src/stores/auth.store';

const schema = loginRequestSchema.pick({ email: true, password: true });

export function LoginPage() {
  const login = useLogin();
  // Unknown (loading or failed) keeps the link; /signup handles the rest.
  const registrationOpen = useHealth().data?.registrationOpen !== false;
  const form = useForm({
    resolver: zodResolver(schema),
    defaultValues: { email: '', password: '' },
  });
  const { errors } = form.formState;

  const onSubmit = form.handleSubmit((values) =>
    login.mutate(
      {
        ...values,
        platform: 'web',
        deviceName: browserDeviceName(navigator.userAgent),
        appVersion: config.version,
        deviceId: useAuthStore.getState().deviceId ?? undefined,
      },
      { onSuccess: startSession },
    ),
  );

  return (
    <AuthLayout
      title="Sign in"
      footer={
        registrationOpen ? (
          <>
            Don't have an account?{' '}
            <Link
              to="/signup"
              className="font-bold text-primary hover:underline"
            >
              Sign up
            </Link>
          </>
        ) : undefined
      }
    >
      <form noValidate onSubmit={onSubmit} className="grid gap-4">
        <FormField label="Email" error={errors.email?.message}>
          {(props) => (
            <Input
              {...props}
              {...form.register('email')}
              type="email"
              autoComplete="username"
              autoFocus
              className={authInputClass}
            />
          )}
        </FormField>
        <FormField label="Password" error={errors.password?.message}>
          {(props) => (
            <Input
              {...props}
              {...form.register('password')}
              type="password"
              autoComplete="current-password"
              className={authInputClass}
            />
          )}
        </FormField>
        {login.isError && (
          <p role="alert" className="text-sm text-destructive">
            {errorMessage(login.error)}
          </p>
        )}
        <Button
          type="submit"
          className="mt-2 h-10 rounded-[10px] font-semibold"
          disabled={login.isPending}
        >
          {login.isPending ? 'Signing in…' : 'Sign in'}
        </Button>
      </form>
    </AuthLayout>
  );
}
