import { createBrowserRouter, Outlet } from 'react-router';
import { AuthGuard } from 'src/guards/auth.guard';
import { GuestGuard } from 'src/guards/guest.guard';

import {
  AccountPage,
  DevicesPage,
  InvitationsPage,
  LoginPage,
  PortalShell,
  RegisterPage,
  VaultPage,
  VaultsPage,
} from './elements';
import { NotFoundPage, RouteErrorPage } from './pages/errors';

export const router = createBrowserRouter([
  {
    errorElement: <RouteErrorPage />,
    children: [
      {
        element: (
          <GuestGuard>
            <Outlet />
          </GuestGuard>
        ),
        children: [
          { path: '/login', element: <LoginPage /> },
          { path: '/signup', element: <RegisterPage /> },
        ],
      },
      {
        element: (
          <AuthGuard>
            <PortalShell />
          </AuthGuard>
        ),
        children: [
          { path: '/', element: <AccountPage /> },
          { path: '/devices', element: <DevicesPage /> },
          { path: '/vaults', element: <VaultsPage /> },
          { path: '/vaults/:vaultId', element: <VaultPage /> },
          { path: '/invitations', element: <InvitationsPage /> },
          { path: '*', element: <NotFoundPage /> },
        ],
      },
    ],
  },
]);
