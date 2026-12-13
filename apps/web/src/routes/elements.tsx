import { type ComponentType, lazy, type ReactNode, Suspense } from 'react';

import { PageFallback, ScreenFallback } from './fallbacks';

const Loadable = <P extends object>(
  Component: ComponentType<P>,
  fallback: ReactNode = <PageFallback />,
) =>
  function LoadableComponent(props: P) {
    return (
      <Suspense fallback={fallback}>
        <Component {...props} />
      </Suspense>
    );
  };

export const LoginPage = Loadable(
  lazy(() =>
    import('./pages/auth/login.page').then((m) => ({ default: m.LoginPage })),
  ),
  <ScreenFallback />,
);

export const RegisterPage = Loadable(
  lazy(() =>
    import('./pages/auth/register.page').then((m) => ({
      default: m.RegisterPage,
    })),
  ),
  <ScreenFallback />,
);

export const PortalShell = Loadable(
  lazy(() =>
    import('./layouts/portal-shell').then((m) => ({ default: m.PortalShell })),
  ),
  <ScreenFallback />,
);

export const AccountPage = Loadable(
  lazy(() =>
    import('./pages/account/account.page').then((m) => ({
      default: m.AccountPage,
    })),
  ),
);

export const DevicesPage = Loadable(
  lazy(() =>
    import('./pages/devices/devices.page').then((m) => ({
      default: m.DevicesPage,
    })),
  ),
);

export const VaultsPage = Loadable(
  lazy(() =>
    import('./pages/vaults/vaults.page').then((m) => ({
      default: m.VaultsPage,
    })),
  ),
);

export const VaultPage = Loadable(
  lazy(() =>
    import('./pages/vaults/vault.page').then((m) => ({ default: m.VaultPage })),
  ),
);

export const InvitationsPage = Loadable(
  lazy(() =>
    import('./pages/invitations/invitations.page').then((m) => ({
      default: m.InvitationsPage,
    })),
  ),
);
