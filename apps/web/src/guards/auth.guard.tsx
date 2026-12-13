import type { ReactNode } from 'react';
import { Navigate, useLocation } from 'react-router';
import { isSignedIn, useAuthStore } from 'src/stores/auth.store';

export function AuthGuard({ children }: { children: ReactNode }) {
  const signedIn = useAuthStore(isSignedIn);
  const location = useLocation();
  if (!signedIn) {
    return <Navigate to="/login" state={{ from: location }} replace />;
  }
  return children;
}
