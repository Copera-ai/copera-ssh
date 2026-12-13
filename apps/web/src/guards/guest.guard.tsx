import type { ReactNode } from 'react';
import { Navigate, useLocation } from 'react-router';
import { isSignedIn, useAuthStore } from 'src/stores/auth.store';

interface FromState {
  from?: { pathname: string; search?: string };
}

export function GuestGuard({ children }: { children: ReactNode }) {
  const signedIn = useAuthStore(isSignedIn);
  const location = useLocation();
  if (signedIn) {
    const from = (location.state as FromState | null)?.from;
    const to = from ? `${from.pathname}${from.search ?? ''}` : '/';
    return <Navigate to={to} replace />;
  }
  return children;
}
